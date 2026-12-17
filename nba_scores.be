# @name    NBA Scores
# @desc    Nightly NBA live score ticker with per-game top scorers from ESPN
# @author  Antigravity
# @version 1.4
# @config  every     number "Refresh"       default=60 min=15 max=300 unit=s help="How often to fetch live scores"
# @config  dwell     number "Screen time"   default=4 min=2 max=15 unit=s help="Seconds per score or top-scorers screen"
# @config  mode      select "Cycle mode"    default=cycle options=cycle,turn help="Cycle all games in one turn, or one game per turn"
# @config  filter    select "Games"         default=all options=all,live,final help="Show all games, live only, or finals only"
# @config  clutch    bool   "Crunch focus"  default=true help="Only cycle active Q4 (<=2m, <=9pt) or OT games"
# @config  fav       text   "Favorite team" default="" maxlen=16 help="Optional 3-letter team code to pin first (e.g. BOS, LAL)"
# @config  show_stat select "Scorer stats"  default=pts options=pts,line help="Points only (TATUM 31) or full stat line"
# @config  lead_freq select "Top scorers"   default=alt options=alt,always,off help="Show top scorers every other cycle, every cycle, or off"
# @config  time24    bool   "24-hour time"  default=false help="Show pregame tipoff times in 24-hour format"
# @config  dec_sep   select "Decimal separator"  default=period options=period,comma help="Decimal separator for pregame averages"
# @config  hide_idle bool   "Hide if empty" default=false help="Skip app in rotation when no games match"
# @config  feed_url  text   "Feed URL"      default="https://site.api.espn.com/apis/site/v2/sports/basketball/nba/scoreboard" group="Advanced" help="ESPN NBA scoreboard JSON endpoint"

import string

class NbaScores
  var url, period, dwell_ms, mode, filter, clutch, fav, show_stat, lead_freq, time24, dec_sep, hide_idle
  var live_c, live_dim, lead_c, fg
  var http_opts, name_scroll_opts, mini_scroll_opts, team_cols, abbr_fix
  var ticks, in_flight, loaded, fails, last_err, err_str, empty_str, in_clutch
  var items, slides, score_slides
  var show_ms, manual, cur_slide, turn_game, pass

  def init()
    var u = store.get("feed_url")
    if u == nil || u == ""
      u = "https://site.api.espn.com/apis/site/v2/sports/basketball/nba/scoreboard"
    end
    self.url = u

    self.period = max(15, int(store.get("every")))
    self.dwell_ms = max(2, int(store.get("dwell"))) * 1000
    self.mode = store.get("mode")
    self.filter = store.get("filter")
    self.clutch = store.get("clutch")

    self.abbr_fix = {
      "GS": "GSW", "NY": "NYK", "NO": "NOP",
      "SA": "SAS", "UTAH": "UTA", "WSH": "WAS"
    }

    var fv = store.get("fav")
    if type(fv) == "string"
      var fm = re.search("([A-Za-z]+)", fv)
      if fm != nil
        var fup = string.toupper(fm[1])
        self.fav = self.abbr_fix.find(fup, fup)
      else
        self.fav = ""
      end
    else
      self.fav = ""
    end

    self.show_stat = store.get("show_stat")
    self.lead_freq = store.get("lead_freq")
    self.time24 = store.get("time24")
    self.dec_sep = store.get("dec_sep")
    self.hide_idle = store.get("hide_idle")
    self.live_c = 0x00E676
    self.live_dim = 0x004021
    self.lead_c = 0xFFD54F
    self.fg = settings.get("textColor")
    if self.fg == nil self.fg = 0xFFFFFF end

    self.http_opts = {"cap": 393216, "timeout": 15}
    self.name_scroll_opts = {"mode": "wrap", "speed": 95, "holdMs": 600, "gap": 12, "repeat": 0}
    self.mini_scroll_opts = {"mode": "wrap", "speed": 110, "holdMs": 400, "gap": 12, "repeat": 0}

    self.team_cols = {
      "ATL": 0xE03A3E, "BOS": 0x00C853, "BKN": 0xCCCCCC, "CHA": 0x00C4D4,
      "CHI": 0xFF2B3A, "CLE": 0xD43850, "DAL": 0x2997FF, "DEN": 0xFEC524,
      "DET": 0xFF3344, "GSW": 0xFFC72C, "HOU": 0xFF2848, "IND": 0xFFCC00,
      "LAC": 0x3399FF, "LAL": 0xB86BFF, "MEM": 0x6E9ECF, "MIA": 0xF9423A,
      "MIL": 0x22B14C, "MIN": 0x33B5E5, "NOP": 0xD4AF37, "NYK": 0xFF6D1A,
      "OKC": 0x00A8FF, "ORL": 0x1E90FF, "PHI": 0x3B82F6, "PHX": 0xFF7B29,
      "POR": 0xEE3344, "SAC": 0xA855F7, "SAS": 0xB8C4CC, "TOR": 0xFF2E4C,
      "UTA": 0xFFE135, "WAS": 0x4DA6FF
    }

    self.ticks = 0
    self.in_flight = false
    self.loaded = false
    self.fails = 0
    self.last_err = 0
    self.err_str = ""
    self.in_clutch = false
    if self.filter == "live"
      self.empty_str = "NO LIVE"
    elif self.filter == "final"
      self.empty_str = "NO FINALS"
    else
      self.empty_str = "NO GAMES"
    end

    self.items = []
    self.slides = []
    self.score_slides = []
    self.show_ms = now_ms()
    self.manual = false
    self.cur_slide = 0
    self.turn_game = 0
    self.pass = 0
  end

  def jstr(s, needle, lo, hi)
    var i = string.find(s, needle, lo)
    if i < 0 || i >= hi return "" end
    var vs = i + size(needle)
    var ve = string.find(s, "\"", vs)
    if ve < 0 || ve > hi return "" end
    return vs < ve ? s[vs .. ve - 1] : ""
  end

  def on_body(body, status)
    self.in_flight = false
    if body == nil || status != 200
      self.fails += 1
      self.last_err = status
      self.err_str = status > 0 ? "HTTP " + str(status) : "OFFLINE"
      return
    end

    var blen = size(body)
    if string.find(body, "\"events\":[", 0) < 0
      self.fails += 1
      self.last_err = -1
      self.err_str = "NO DATA"
      return
    end

    var b_clutch_fav = []
    var b_clutch = []
    var b_fav = []
    var b_live = []
    var b_fin = []
    var b_pre = []

    var pos = 0
    while true
      var p = string.find(body, "\"competitions\":[", pos)
      if p < 0 break end
      var p2 = string.find(body, "\"competitions\":[", p + 16)
      var endp = p2 >= 0 ? p2 : blen
      pos = endp

      var st_i = string.find(body, "\"status\":{", p)
      if st_i < 0 || st_i >= endp continue end
      var h1 = string.find(body, "\"homeAway\":\"", p)
      if h1 < 0 || h1 >= st_i continue end
      var h2 = string.find(body, "\"homeAway\":\"", h1 + 12)
      if h2 < 0 || h2 >= st_i continue end

      # Status block
      var st_end = st_i + 600
      if st_end > endp st_end = endp end
      var state = self.jstr(body, "\"state\":\"", st_i, st_end)
      var gst = 1
      if state == "in" gst = 2
      elif state == "post" gst = 3 end

      if self.filter == "live" && gst != 2 continue end
      if self.filter == "final" && gst != 3 continue end

      var sdet = string.toupper(self.jstr(body, "\"shortDetail\":\"", st_i, st_end))
      var dclk = self.jstr(body, "\"displayClock\":\"", st_i, st_end)
      var st_slice = body[st_i .. st_end - 1]
      var period = 0
      var pm = re.search("\"period\":(\\d+)", st_slice)
      if pm != nil period = int(num(pm[1], 0)) end
      var clk_s = -1.0
      var clm = re.search("\"clock\":([0-9.]+)", st_slice)
      if clm != nil
        var cv = num(clm[1])
        if cv != nil clk_s = cv end
      end
      if clk_s < 0 && dclk != ""
        var dm = re.search("^(\\d+):([0-9.]+)$", dclk)
        if dm != nil
          clk_s = num(dm[1], 0) * 60 + num(dm[2], 0)
        else
          var dv = num(dclk)
          if dv != nil clk_s = dv end
        end
      end

      # Extract away (0) and home (1) competitor details
      var tris = ["AWY", "HME"]
      var scs = [0, 0]
      var recs = ["", ""]
      var lnames = ["", ""]
      var lpts = ["", ""]
      var llines = ["", ""]

      for ci : 0 .. 1
        var lo = ci == 0 ? h1 : h2
        var hi = ci == 0 ? h2 : st_i
        var side = body[lo + 12] == "h" ? 1 : 0

        var ti = string.find(body, "\"team\":{", lo)
        if ti < 0 || ti >= hi ti = lo end
        var ab = string.toupper(self.jstr(body, "\"abbreviation\":\"", ti, hi))
        if ab != "" tris[side] = self.abbr_fix.find(ab, ab) end

        var sc_s = self.jstr(body, "\"score\":\"", ti, hi)
        if sc_s != "" scs[side] = int(num(sc_s, 0)) end

        var ri = string.find(body, "\"type\":\"total\"", lo)
        if ri >= 0 && ri < hi
          recs[side] = self.jstr(body, "\"summary\":\"", ri, hi)
        end

        var ldrs = string.find(body, "\"leaders\":[", lo)
        if ldrs >= 0 && ldrs < hi
          var li = string.find(body, "\"name\":\"points\"", ldrs)
          if li < 0 || li >= hi
            li = string.find(body, "\"name\":\"pointsPerGame\"", ldrs)
          end
          if li >= 0 && li < hi
            var le = string.find(body, "\"name\":\"rebounds", li + 10)
            if le < 0 || le > hi le = hi end
            var pts_v = self.jstr(body, "\"displayValue\":\"", li, le)
            var ai = string.find(body, "\"athlete\":{", li)
            var full_nm = (ai >= 0 && ai < le) ? self.jstr(body, "\"displayName\":\"", ai, le) : ""
            if full_nm != ""
              var parts = re.matchall("\\S+", full_nm)
              if parts != nil && size(parts) > 0
                var idx = size(parts) - 1
                var tail = string.toupper(parts[idx])
                if idx >= 1 && (tail == "JR." || tail == "JR" || tail == "SR." || tail == "SR" ||
                                tail == "II" || tail == "III" || tail == "IV" || tail == "V")
                  idx -= 1
                end
                lnames[side] = string.toupper(parts[idx])
              end
              lpts[side] = pts_v
              var rati = string.find(body, "\"name\":\"rating\"", li)
              if rati >= 0 && rati < hi
                var rai = string.find(body, "\"athlete\":{", rati)
                var rnm = (rai >= 0 && rai < hi) ? self.jstr(body, "\"displayName\":\"", rai, hi) : ""
                if rnm == full_nm
                  llines[side] = self.jstr(body, "\"displayValue\":\"", rati, hi)
                end
              end
            end
          end
        end
      end

      var is_clutch = false
      if gst == 2
        if period >= 5
          is_clutch = true
        elif period == 4 && clk_s >= 0 && clk_s <= 120.0
          var diff = scs[0] - scs[1]
          if diff < 0 diff = -diff end
          if diff <= 9
            is_clutch = true
          end
        end
      end

      var rec = [
        gst, tris[0], tris[1], scs[0], scs[1], recs[0], recs[1],
        sdet, period, dclk,
        lnames[0], lpts[0], llines[0],
        lnames[1], lpts[1], llines[1],
        is_clutch
      ]

      var is_fav = (self.fav != "" && (tris[0] == self.fav || tris[1] == self.fav))
      if is_clutch
        if is_fav
          b_clutch_fav.push(rec)
        else
          b_clutch.push(rec)
        end
      end

      if is_fav
        b_fav.push(rec)
      elif gst == 2
        b_live.push(rec)
      elif gst == 3
        b_fin.push(rec)
      else
        b_pre.push(rec)
      end
    end

    var ordered = []
    var clutch_active = (self.clutch && (size(b_clutch_fav) > 0 || size(b_clutch) > 0))
    if clutch_active
      for r : b_clutch_fav if size(ordered) < 16 ordered.push(r) end end
      for r : b_clutch if size(ordered) < 16 ordered.push(r) end end
    else
      for r : b_fav if size(ordered) < 16 ordered.push(r) end end
      for r : b_live if size(ordered) < 16 ordered.push(r) end end
      for r : b_fin if size(ordered) < 16 ordered.push(r) end end
      for r : b_pre if size(ordered) < 16 ordered.push(r) end end
    end

    self.in_clutch = clutch_active
    self.fails = 0
    self.last_err = 0
    self.err_str = ""
    self.loaded = true
    self.rebuild(ordered)
  end

  def rebuild(raw_games)
    var w = width()
    var n = size(raw_games)
    var items = []
    var slides = []
    var score_slides = []
    var dim_c = 0x8899AA
    var sub_c = 0x556677
    var is_line = (self.show_stat == "line")

    for i : 0 .. n - 1
      var r = raw_games[i]
      var gst = r[0]
      var a_tri = r[1]
      var h_tri = r[2]
      var a_sc = r[3]
      var h_sc = r[4]
      var a_rec = r[5]
      var h_rec = r[6]
      var st_txt = r[7]
      var period = r[8]
      var dclk = r[9]
      var a_ln = r[10]
      var a_pts_s = r[11]
      var a_raw_l = r[12]
      var h_ln = r[13]
      var h_pts_s = r[14]
      var h_raw_l = r[15]
      var is_cl = r[16]

      var a_col = self.team_cols.find(a_tri, 0xFF8822)
      var h_col = self.team_cols.find(h_tri, 0xFF8822)
      var has_lead = (a_ln != "" || h_ln != "")

      # Format status column (top + bottom lines)
      var st_top = ""
      var st_bot = ""
      var st_top_c = dim_c
      var st_bot_c = sub_c
      var mini_st = st_txt

      if gst == 2
        st_top_c = is_cl ? 0xFF5533 : self.live_c
        st_bot_c = is_cl ? 0xFFE082 : 0xC8FFD8
        var p_lbl = period <= 4 ? "Q" + str(period) : (period == 5 ? "OT" : str(period - 4) + "OT")
        if string.find(st_txt, "HALF") >= 0
          st_top = "HALF"
          mini_st = "HALF"
        elif string.find(st_txt, "END") == 0
          st_top = "END"
          st_bot = period > 0 ? p_lbl : ""
          mini_st = st_bot != "" ? "END " + st_bot : "END"
        elif period > 0
          st_top = p_lbl
          if dclk != "" && dclk != "0.0" && dclk != "0:00"
            st_bot = dclk
            mini_st = st_top + " " + st_bot
          else
            mini_st = st_top
          end
        else
          st_top = st_txt != "" ? st_txt : "LIVE"
          mini_st = st_top
        end
      elif gst == 3
        st_top_c = 0xAABBCC
        var om = re.search("(\\d*OT)", st_txt)
        st_top = text_ink_width("FINAL") <= 17 ? "FINAL" : "F"
        if om != nil
          st_top = "F"
          st_bot = om[1]
          st_bot_c = 0xFFAA00
          mini_st = "F/" + om[1]
        else
          mini_st = "FINAL"
        end
      else
        st_top_c = 0x88CCFF
        st_bot_c = 0x557799
        var tm = re.search("(\\d+):(\\d+)\\s*([AP])M", st_txt)
        if tm != nil
          if self.time24
            var hh = int(num(tm[1], 0))
            if tm[3] == "P" && hh < 12 hh += 12
            elif tm[3] == "A" && hh == 12 hh = 0 end
            var hh_s = hh < 10 ? "0" + str(hh) : str(hh)
            st_top = hh_s + ":" + tm[2]
            mini_st = st_top + " ET"
          else
            st_top = tm[1] + ":" + tm[2]
            st_bot = tm[3] + "M"
            mini_st = st_top + tm[3] + " ET"
          end
        else
          st_top = st_txt != "" ? st_txt : "PRE"
          mini_st = st_top
        end
      end

      # Score / record strings and colors
      var a_val = ""
      var h_val = ""
      var a_val_c = self.fg
      var h_val_c = self.fg
      if gst == 1
        a_val = a_rec
        h_val = h_rec
        a_val_c = dim_c
        h_val_c = dim_c
      else
        a_val = str(a_sc)
        h_val = str(h_sc)
        if a_sc > h_sc
          a_val_c = self.fg
          h_val_c = dim_c
        elif h_sc > a_sc
          a_val_c = dim_c
          h_val_c = self.fg
        end
      end

      # Measure 52x16 Score screen coordinates
      var tri_end = 1 + max(text_ink_width(a_tri), text_ink_width(h_tri))
      var st_w = max(text_ink_width(st_top), st_bot != "" ? text_ink_width(st_bot) : 0)
      var r_col = max(15, st_w)
      if r_col > w - tri_end - 8
        r_col = max(12, w - tri_end - 8)
      end
      var sx = w - r_col
      var div_x = sx - 2
      var score_r = div_x - 1

      var a_vw = a_val != "" ? text_ink_width(a_val) : 0
      var h_vw = h_val != "" ? text_ink_width(h_val) : 0
      var win = 0
      var win_x = -1
      if gst == 3 && a_sc != h_sc
        win = a_sc > h_sc ? 1 : 2
        if score_r - 3 - max(a_vw, h_vw) >= tri_end + 1
          score_r -= 3
          win_x = score_r + 1
        end
      end
      var a_val_x = score_r - a_vw
      var h_val_x = score_r - h_vw

      if gst == 1
        var max_vw = max(a_vw, h_vw)
        if max_vw > score_r - (tri_end + 1)
          if max_vw <= (sx - 1) - (tri_end + 1)
            div_x = -1
            score_r = sx - 1
            a_val_x = score_r - a_vw
            h_val_x = score_r - h_vw
          else
            a_val = ""
            h_val = ""
          end
        end
      end

      var st_top_x = sx + (w - sx - text_ink_width(st_top)) / 2
      if st_top_x < sx st_top_x = sx end
      var st_bot_x = st_bot != "" ? sx + (w - sx - text_ink_width(st_bot)) / 2 : sx
      if st_bot_x < sx st_bot_x = sx end

      # Measure 52x16 Top Scorers screen coordinates
      if self.dec_sep == "comma"
        if a_pts_s != "" a_pts_s = string.replace(a_pts_s, ".", ",") end
        if h_pts_s != "" h_pts_s = string.replace(h_pts_s, ".", ",") end
      end
      var a_disp = a_ln != "" ? a_ln : (gst == 1 ? "PREGAME" : "--")
      var h_disp = h_ln != "" ? h_ln : (gst == 1 ? mini_st : "--")
      var a_pts_w = a_pts_s != "" ? text_ink_width(a_pts_s) : 0
      var h_pts_w = h_pts_s != "" ? text_ink_width(h_pts_s) : 0
      var a_pts_x = w - a_pts_w
      var h_pts_x = w - h_pts_w

      var name_x = 1 + max(text_ink_width(a_tri), text_ink_width(h_tri)) + 2
      var a_nx = name_x
      var h_nx = name_x
      var a_nw = is_line ? (w - a_nx) : ((a_pts_s != "" ? a_pts_x - 2 : w) - a_nx)
      var h_nw = is_line ? (w - h_nx) : ((h_pts_s != "" ? h_pts_x - 2 : w) - h_nx)
      if a_nw < 4 a_nw = 4 end
      if h_nw < 4 h_nw = 4 end
      var a_nscroll = text_ink_width(a_disp) > a_nw
      var h_nscroll = text_ink_width(h_disp) > h_nw

      # Optional full stat line runs for show_stat == "line"
      var a_line_runs = nil
      var h_line_runs = nil
      if is_line
        var lruns = [nil, nil]
        for side : 0 .. 1
          var ln = side == 0 ? a_ln : h_ln
          var disp = side == 0 ? a_disp : h_disp
          var ps = side == 0 ? a_pts_s : h_pts_s
          var rl = side == 0 ? a_raw_l : h_raw_l
          if ln == ""
            lruns[side] = [[disp, dim_c]]
          else
            var runs = [[ln + " ", self.fg]]
            var toks = rl != "" ? re.matchall("[0-9.]+\\s+[A-Z]+", string.toupper(rl)) : nil
            if toks != nil && size(toks) > 0
              var k = 0
              for tk : toks
                if k >= 3 break end
                var tm2 = re.search("([0-9.]+)\\s+([A-Z])", tk)
                if tm2 != nil
                  if k > 0 runs.push([" ", sub_c]) end

                  # change decimal separator
                  var avg_s = self.dec_sep == "comma" ? string.replace(tm2[1], ".", ",") : tm2[1]
                  runs.push([avg_s, k == 0 ? self.lead_c : self.fg])
                  runs.push([tm2[2], sub_c])
                  k += 1
                end
              end
            else
              runs.push([ps, self.lead_c])
              runs.push(["P", sub_c])
            end
            lruns[side] = runs
          end
        end
        a_line_runs = lruns[0]
        h_line_runs = lruns[1]
      end

      # Pre-build 32x8 mini scroll runs
      var mini_score = nil
      if gst == 1
        mini_score = [[a_tri, a_col], [" @ ", dim_c], [h_tri, h_col], [" " + mini_st, st_top_c]]
      else
        mini_score = [
          [a_tri + " ", a_col], [a_val + " ", a_val_c],
          [h_tri + " ", h_col], [h_val + " ", h_val_c],
          [mini_st, st_top_c]
        ]
      end

      var mini_lead = nil
      if has_lead
        mini_lead = []
        if a_ln != ""
          mini_lead.push([a_tri + " ", a_col])
          mini_lead.push([a_ln + " ", self.fg])
          mini_lead.push([a_pts_s, self.lead_c])
        end
        if a_ln != "" && h_ln != ""
          mini_lead.push([" / ", sub_c])
        end
        if h_ln != ""
          mini_lead.push([h_tri + " ", h_col])
          mini_lead.push([h_ln + " ", self.fg])
          mini_lead.push([h_pts_s, self.lead_c])
        end
      else
        mini_lead = [[a_tri + " @ " + h_tri + " ", dim_c], [mini_st, st_top_c]]
      end

      items.push([
        gst, has_lead, a_tri, h_tri, a_col, h_col,
        a_val, h_val, a_val_x, h_val_x, a_val_c, h_val_c,
        div_x, st_top, st_top_x, st_top_c, st_bot, st_bot_x, st_bot_c,
        a_disp, h_disp, a_pts_s, h_pts_s, a_pts_x, h_pts_x,
        a_nx, a_nw, a_nscroll, h_nx, h_nw, h_nscroll,
        a_line_runs, h_line_runs, mini_score, mini_lead,
        win, win_x
      ])

      score_slides.push([i, 0])
      slides.push([i, 0])
      if has_lead
        slides.push([i, 1])
      end
    end

    self.items = items
    self.slides = slides
    self.score_slides = score_slides
    if size(slides) == 0
      self.cur_slide = 0
    elif self.cur_slide >= size(slides)
      self.cur_slide = 0
    end
    if n == 0
      self.turn_game = 0
    elif self.turn_game >= n
      self.turn_game = 0
    end
  end

  def loop()
    if self.ticks <= 0
      self.ticks = self.in_clutch ? min(self.period, 15) : self.period
      if !self.in_flight
        self.in_flight = true
        http.get(self.url, / b, st -> self.on_body(b, st), self.http_opts)
      end
    end
    self.ticks -= 1
  end

  def should_show()
    if self.hide_idle && self.loaded && size(self.items) == 0
      return false
    end
    return true
  end

  def duration()
    var n = size(self.items)
    if !self.loaded || n == 0 return 0 end
    var with_leads = (self.lead_freq == "always") || (self.lead_freq == "alt" && self.pass == 1)
    if self.mode == "turn"
      var g = self.items[self.turn_game % n]
      return (with_leads && g[1]) ? (2 * self.dwell_ms) : self.dwell_ms
    end
    var cnt = with_leads ? size(self.slides) : size(self.score_slides)
    var total = cnt * self.dwell_ms
    if total > 180000 total = 180000 end
    return total
  end

  def on_show()
    self.show_ms = now_ms()
    self.manual = false
  end

  def on_hide()
    self.manual = false
    var n = size(self.items)
    if self.mode == "turn" && n > 0
      self.turn_game = (self.turn_game + 1) % n
      if self.turn_game == 0
        self.pass = 1 - self.pass
      end
    elif n > 0
      self.pass = 1 - self.pass
    end
  end

  # TC002 knob navigation:
  # - left / right: step backward / forward through all slides (scores + top scorers)
  # - press: toggle Score <-> Top Scorers for the current game (or force refresh if none)
  # Entering manual mode pauses auto-cycling until the app rotates out (on_hide).
  def on_knob(event)
    var ns = size(self.slides)
    var n = size(self.items)
    # Ignore long-press / release so built-in clock actions still work
    if event != "right" && event != "left" && event != "press"
      return false
    end
    # While loading or when no games are listed, pressing the knob forces a refresh
    if ns == 0
      if event == "press" self.ticks = 0 end
      return true
    end

    # On first knob input, sync cur_slide to whatever (game, sub-screen) auto-cycling
    # is currently showing so manual stepping continues smoothly from the visible frame.
    if !self.manual
      var el = now_ms() - self.show_ms
      if el < 0 el = 0 end
      var gi = 0
      var sub = 0
      var with_leads = (self.lead_freq == "always") || (self.lead_freq == "alt" && self.pass == 1)
      if self.mode == "turn" && n > 0
        # Mirror draw()'s turn-mode logic to see if we're on score (0) or top scorers (1)
        gi = self.turn_game % n
        if with_leads && self.items[gi][1] && (int(el / self.dwell_ms) % 2) == 1
          sub = 1
        end
      elif n > 0
        var stp = int(el / self.dwell_ms)
        var sl = nil
        if self.lead_freq == "always"
          sl = self.slides[stp % ns]
        elif self.lead_freq == "off"
          sl = self.score_slides[stp % n]
        else
          var idx = stp % (n + ns)
          if self.pass == 0
            sl = idx < n ? self.score_slides[idx] : self.slides[idx - n]
          else
            sl = idx < ns ? self.slides[idx] : self.score_slides[idx - ns]
          end
        end
        gi = sl[0]
        sub = sl[1]
      end
      # Locate (gi, sub) inside the full self.slides list (which always includes all games)
      self.cur_slide = 0
      for si : 0 .. ns - 1
        if self.slides[si][0] == gi && self.slides[si][1] == sub
          self.cur_slide = si
          break
        end
      end
    end

    if event == "right"
      # Advance to the next slide (wraps around)
      self.cur_slide = (self.cur_slide + 1) % ns
      self.manual = true
      return true
    elif event == "left"
      # Step back to the previous slide (wraps around)
      self.cur_slide = (self.cur_slide + ns - 1) % ns
      self.manual = true
      return true
    else
      # Press: flip between Score (0) and Top Scorers (1) for the current game;
      # if this game has no alternate screen, trigger an immediate data refresh instead.
      var cur = self.slides[self.cur_slide % ns]
      var next_sub = 1 - cur[1]
      var found = false
      for si : 0 .. ns - 1
        if self.slides[si][0] == cur[0] && self.slides[si][1] == next_sub
          self.cur_slide = si
          found = true
          break
        end
      end
      if !found self.ticks = 0 end
      self.manual = true
      return true
    end
  end

  def on_button(btn)
    if btn == "select"
      self.ticks = 0
      return true
    end
    return false
  end

  def draw()
    clear()
    var w = width()
    var h = height()
    var n = size(self.items)

    # Loading, error, or no-games screen with hand-drawn basketball
    if !self.loaded || n == 0
      if h >= 16
        # 11x11 basketball at (2, 2)
        rect_fill(5, 2, 5, 11, 0xE86A17)
        rect_fill(3, 3, 9, 9, 0xE86A17)
        rect_fill(2, 5, 11, 5, 0xE86A17)
        rect_fill(4, 3, 3, 2, 0xFF8C2A)
        pixel(3, 4, 0xFF8C2A)
        line(7, 2, 7, 12, 0x5A2408)
        line(2, 7, 12, 7, 0x5A2408)
        line(4, 3, 5, 5, 0x5A2408)
        line(5, 5, 5, 9, 0x5A2408)
        line(5, 9, 4, 11, 0x5A2408)
        line(10, 3, 9, 5, 0x5A2408)
        line(9, 5, 9, 9, 0x5A2408)
        line(9, 9, 10, 11, 0x5A2408)

        text(16, 6, "NBA", 0xFF8822)
        if !self.loaded && self.fails > 0
          text(16, 14, self.err_str, 0xFF4433)
        elif !self.loaded
          text(16, 14, "LOADING", 0x8899AA)
        else
          text(16, 14, self.empty_str, 0x8899AA)
        end
      else
        # 7x7 mini basketball at (0, 0)
        rect_fill(2, 0, 3, 7, 0xE86A17)
        rect_fill(1, 1, 5, 5, 0xE86A17)
        rect_fill(0, 2, 7, 3, 0xE86A17)
        line(3, 0, 3, 6, 0x5A2408)
        line(0, 3, 6, 3, 0x5A2408)
        if !self.loaded && self.fails > 0
          text(9, 6, self.err_str, 0xFF4433)
        elif !self.loaded
          text(9, 6, "NBA...", 0x8899AA)
        else
          text(9, 6, self.empty_str, 0x8899AA)
        end
      end
      return
    end

    # Resolve active game index and sub-screen (0 = score, 1 = top scorers)
    var gi = 0
    var sub = 0
    var ns = size(self.slides)
    var el = now_ms() - self.show_ms
    if el < 0 el = 0 end
    if self.manual && ns > 0
      var sl = self.slides[self.cur_slide % ns]
      gi = sl[0]
      sub = sl[1]
    elif self.mode == "turn"
      gi = self.turn_game % n
      var with_leads = (self.lead_freq == "always") || (self.lead_freq == "alt" && self.pass == 1)
      if with_leads && self.items[gi][1] && (int(el / self.dwell_ms) % 2) == 1
        sub = 1
      end
    elif ns > 0
      var stp = int(el / self.dwell_ms)
      var sl = nil
      if self.lead_freq == "always"
        sl = self.slides[stp % ns]
      elif self.lead_freq == "off"
        sl = self.score_slides[stp % n]
      else
        var idx = stp % (n + ns)
        if self.pass == 0
          sl = idx < n ? self.score_slides[idx] : self.slides[idx - n]
        else
          sl = idx < ns ? self.slides[idx] : self.score_slides[idx - ns]
        end
      end
      gi = sl[0]
      sub = sl[1]
    end

    var it = self.items[gi]

    if h < 16
      # 32x8 compact ticker
      if sub == 0
        scroll_text(0, 6, w, it[33], self.fg, self.mini_scroll_opts)
      else
        scroll_text(0, 6, w, it[34], self.fg, self.mini_scroll_opts)
      end
      return
    end

    # 52x16 layout
    if sub == 0
      # Screen 0: Game Scoreboard
      text(1, 6, it[2], it[4])
      text(1, 14, it[3], it[5])

      if it[6] != "" text(it[8], 6, it[6], it[10]) end
      if it[7] != "" text(it[9], 14, it[7], it[11]) end

      # Small white left-pointing triangle next to winning score on Final games
      if it[35] > 0 && it[36] >= 0
        var cy = it[35] == 1 ? 3 : 11
        var wx = it[36]
        pixel(wx, cy, 0xFFFFFF)
        line(wx + 1, cy - 1, wx + 1, cy + 1, 0xFFFFFF)
      end

      if it[12] >= 0
        line(it[12], 1, it[12], 13, 0x1A222C)
      end

      if it[16] == ""
        text(it[14], 10, it[13], it[15])
      else
        text(it[14], 6, it[13], it[15])
        text(it[17], 14, it[16], it[18])
      end
    else
      # Screen 1: Per-Team Top Scorers
      text(1, 6, it[2], it[4])
      text(1, 14, it[3], it[5])

      if it[31] != nil
        scroll_text(it[25], 6, it[26], it[31], self.fg, self.name_scroll_opts)
        scroll_text(it[28], 14, it[29], it[32], self.fg, self.name_scroll_opts)
      else
        if it[27]
          scroll_text(it[25], 6, it[26], it[19], self.fg, self.name_scroll_opts)
        else
          text(it[25], 6, it[19], self.fg)
        end
        if it[21] != "" text(it[23], 6, it[21], self.lead_c) end

        if it[30]
          scroll_text(it[28], 14, it[29], it[20], self.fg, self.name_scroll_opts)
        else
          text(it[28], 14, it[20], self.fg)
        end
        if it[22] != "" text(it[24], 14, it[22], self.lead_c) end
      end
    end

    # Bottom row (y = 15): status-coded game pips (bright = active, dim = other)
    # Live = live_c (or red in crunch), Pregame = blue, Finished = white/slate
    if n > 1
      var step = n <= 15 ? 3 : 2
      var pw = step == 3 ? 2 : 1
      var total_w = n * step - 1
      var px0 = (w - total_w) / 2
      if px0 < 0 px0 = 0 end
      for pi : 0 .. n - 1
        var pst = self.items[pi][0]
        var pc = 0x262B33
        if pi == gi
          if pst == 2
            pc = self.in_clutch ? 0xFF4433 : self.live_c
          elif pst == 1
            pc = 0x66CCFF
          else
            pc = 0xFFFFFF
          end
        else
          if pst == 2
            pc = self.live_dim
          elif pst == 1
            pc = 0x163860
          else
            pc = 0x262B33
          end
        end
        rect_fill(px0 + pi * step, 15, pw, 1, pc)
      end
    end

    # Subtle stale indicator dot at top-left if 3+ refreshes failed
    if self.fails >= 3
      pixel(0, 0, 0xFF3322)
    end
  end
end

return NbaScores()
