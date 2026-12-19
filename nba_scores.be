# @name    NBA Scores
# @desc    Nightly NBA live score ticker with per-game top scorers from ESPN
# @author  Antigravity
# @version 1.4
# @config  every     number "Refresh"       default=60 min=15 max=300 unit=s help="How often to fetch live scores"
# @config  dwell     number "Screen time"   default=4 min=2 max=15 unit=s help="Seconds per score or top-scorers screen"
# @config  filter    select "Games"         default=all options=all,live,final help="Show all games, live only, or finals only"
# @config  clutch    bool   "Crunch focus"  default=true help="Only cycle active Q4 (<=2m, <=9pt) or OT games"
# @config  fav       text   "Favorite team" default="" maxlen=16 help="Optional 3-letter team code to pin first (e.g. BOS, LAL)"
# @config  lead_freq select "Top scorers"   default=alt options=alt,always,off help="Show top scorers every other cycle, every cycle, or off"
# @config  time_fmt  select "Time format"   default=12-hour options=12-hour,24-hour help="Time format for tipoff times"
# @config  dec_sep   select "Decimal separator"  default=period options=period,comma help="Decimal separator for pregame averages"
# @config  hide_idle bool   "Hide if empty" default=false help="Skip app in rotation when no games match"
# @config  feed_url  text   "Feed URL"      default="https://site.api.espn.com/apis/site/v2/sports/basketball/nba/scoreboard" group="Advanced" help="ESPN NBA scoreboard JSON endpoint"

import string

class NbaScores
  var url, period, dwell_ms, filter, clutch, fav, lead_freq, time24, dec_sep, hide_idle
  var live_c, live_dim, lead_c, fg
  var http_opts, name_scroll_opts, mini_scroll_opts, team_cols, abbr_fix
  var ticks, in_flight, loaded, fails, last_err, err_str, empty_str, in_clutch
  var items, slides, score_slides, cyc_slides, cyc_scores
  var show_ms, pass, pinned, browse_slide, browse_until

  def init()
    var u = store.get("feed_url")
    if u == nil || u == ""
      u = "https://site.api.espn.com/apis/site/v2/sports/basketball/nba/scoreboard"
    end
    self.url = u

    self.period = max(15, int(store.get("every")))
    self.dwell_ms = max(2, int(store.get("dwell"))) * 1000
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

    self.lead_freq = store.get("lead_freq") # "always", "alt", or "off"
    self.time24 = store.get("time_fmt") == "24-hour"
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
    self.cyc_slides = []
    self.cyc_scores = []
    self.show_ms = now_ms()
    self.pass = 0
    self.pinned = {}
    self.browse_slide = -1
    self.browse_until = 0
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

    var b_fav = []
    var b_live = []
    var b_fin = []
    var b_pre = []
    var has_clutch = false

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
      var gst = 1 # game state: 1=scheduled, 2=in-progress, 3=final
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

      # Determine if this game involves the favorite team (if any)
      var is_fav = (self.fav != "" && (tris[0] == self.fav || tris[1] == self.fav))
      if is_clutch has_clutch = true end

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

    # Keep all games in the ordered list so row-15 pips always stay visible;
    # crunch games are auto-pinned inside rebuild_pins() when self.clutch is true.
    var ordered = []
    for r : b_fav if size(ordered) < 16 ordered.push(r) end end
    for r : b_live if size(ordered) < 16 ordered.push(r) end end
    for r : b_fin if size(ordered) < 16 ordered.push(r) end end
    for r : b_pre if size(ordered) < 16 ordered.push(r) end end

    self.in_clutch = (self.clutch && has_clutch)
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

      var name_x = 1 + max(text_ink_width(a_tri), text_ink_width(h_tri)) + 2
      var name_w = max(4, w - name_x)

      # create full stat line runs
      var a_line_runs = nil
      var h_line_runs = nil
      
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

      # if top scorers are available, build a mini scroll run for them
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
        gst, a_tri, h_tri, a_col, h_col, # 0..4
        a_val, h_val, a_val_x, h_val_x, a_val_c, h_val_c, # 5..10
        div_x, st_top, st_top_x, st_top_c, st_bot, st_bot_x, st_bot_c, # 11..17
        name_x, name_w, # 18..19
        a_line_runs, h_line_runs, mini_score, mini_lead, # 20..23
        win, win_x, is_cl, false # 24..27 (26=is_clutch, 27=is_pinned)
      ])

      score_slides.push([i, 0])
      slides.push([i, 0])
      if has_lead
        slides.push([i, 1])
      end
    end

    self.items = items # all games (kept so row-15 pips always stay visible)
    self.slides = slides # all game slides (with top scorers)
    self.score_slides = score_slides # all game slides (scores only)

    # Drop stale manual pins for matchups no longer in the current slate
    var kept_pins = {}
    for idx : 0 .. n - 1
      var k = items[idx][1] + "@" + items[idx][2]
      if self.pinned.find(k) == true
        kept_pins[k] = true
      end
    end
    self.pinned = kept_pins
    if self.browse_slide >= size(slides)
      self.browse_slide = -1
    end
    self.rebuild_pins()
  end

  # Recompute per-game pinned flags (manual pins + auto-pinned crunch games)
  # and select the active auto-cycle lists: pinned games only if any are pinned,
  # otherwise all games.
  def rebuild_pins()
    var n = size(self.items)
    var p_scores = []
    var p_slides = []
    for i : 0 .. n - 1
      var it = self.items[i]
      var k = it[1] + "@" + it[2]
      var pin = (self.clutch && it[26]) || (self.pinned.find(k) == true)
      it[27] = pin
      if pin
        p_scores.push([i, 0])
        p_slides.push([i, 0])
        for sl : self.slides
          if sl[0] == i && sl[1] == 1
            p_slides.push(sl)
            break
          end
        end
      end
    end
    if size(p_scores) > 0
      self.cyc_scores = p_scores
      self.cyc_slides = p_slides
    else
      self.cyc_scores = self.score_slides
      self.cyc_slides = self.slides
    end
  end

  # Total slide count in the active auto-cycle sequence
  def auto_len()
    var nc = size(self.cyc_scores)
    var ns = size(self.cyc_slides)
    if self.lead_freq == "always" return ns end
    if self.lead_freq == "off" return nc end
    return nc + ns
  end

  # Map an auto-cycle step index to its [game_idx, sub_screen] slide
  def auto_slide(stp)
    var nc = size(self.cyc_scores)
    var ns = size(self.cyc_slides)

    # If the lead_freq is "always" or "off", then we only show one type of slide, so just wrap around that list.
    if self.lead_freq == "always"
      return self.cyc_slides[stp % ns]
    elif self.lead_freq == "off"
      return self.cyc_scores[stp % nc]
    end

    var idx = stp % (nc + ns)

    # If the first pass is showing scores, then the second pass shows top scorers;
    # otherwise the first pass shows top scorers, then the second pass shows scores.
    if self.pass == 0
      return idx < nc ? self.cyc_scores[idx] : self.cyc_slides[idx - nc]
    end
    return idx < ns ? self.cyc_slides[idx] : self.cyc_scores[idx - ns]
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
    var n = size(self.cyc_scores)
    if !self.loaded || n == 0 return 0 end
    var with_leads = (self.lead_freq == "always") || (self.lead_freq == "alt" && self.pass == 1)
    var cnt = with_leads ? size(self.cyc_slides) : n
    var total = cnt * self.dwell_ms
    if total > 180000 total = 180000 end
    return total
  end

  def on_show()
    self.show_ms = now_ms()
    self.browse_slide = -1
  end

  def on_hide()
    self.browse_slide = -1
    if size(self.cyc_scores) > 0
      self.pass = 1 - self.pass
    end
  end

  # TC002 knob navigation:
  # - press: pin or unpin the currently displayed game (crunch games stay auto-pinned
  #          while crunch focus is enabled). Auto-cycling restricts to pinned games.
  # - left / right: step across ALL games (pinned and non-pinned) so you can inspect
  #                 or pin any game; after dwell_ms, normal auto-cycling resumes.
  def on_knob(event)
    var ns = size(self.slides)
    var n = size(self.items)
    # Ignore long-press / release so built-in clock actions still work
    if event != "right" && event != "left" && event != "press"
      return false
    end
    # While loading or when no games are listed, pressing the knob forces a refresh
    if ns == 0 || n == 0
      if event == "press" self.ticks = 0 end
      return true
    end

    var now = now_ms()
    var gi = 0
    var sub = 0
    var all_idx = 0

    # Resolve currently visible (gi, sub) and its index in the full self.slides list
    if self.browse_slide >= 0 && now < self.browse_until
      all_idx = self.browse_slide % ns
      var sl = self.slides[all_idx]
      gi = sl[0]
      sub = sl[1]
    else
      var clen = self.auto_len()
      var el = now - self.show_ms
      if el < 0 el = 0 end
      var sl = self.auto_slide(int(el / self.dwell_ms) % clen)
      gi = sl[0]
      sub = sl[1]
      for si : 0 .. ns - 1
        if self.slides[si][0] == gi && self.slides[si][1] == sub
          all_idx = si
          break
        end
      end
    end

    if event == "press"
      var it = self.items[gi]
      # Games in crunch mode cannot be manually unpinned while crunch focus is enabled
      if self.clutch && it[26]
        return true
      end
      var k = it[1] + "@" + it[2]
      if self.pinned.find(k) == true
        self.pinned.remove(k)
      else
        self.pinned[k] = true
      end
      self.rebuild_pins()

      # Keep showing the game just pinned/unpinned for a full dwell before cycling on
      var clen = self.auto_len()
      var found = -1
      for ci : 0 .. clen - 1
        var sl = self.auto_slide(ci)
        if sl[0] == gi && sl[1] == sub
          found = ci
          break
        end
      end
      if found >= 0
        self.browse_slide = -1
        self.show_ms = now - found * self.dwell_ms
      else
        # Game was just unpinned while other pinned games remain: show feedback briefly,
        # then draw() will resume auto-cycling onto the next pinned game.
        self.browse_slide = all_idx
        self.browse_until = now + self.dwell_ms
      end
      return true
    end

    # Rotate left / right across ALL games (pinned and non-pinned)
    var next_all = event == "right" ? (all_idx + 1) % ns : (all_idx + ns - 1) % ns
    self.browse_slide = next_all
    self.browse_until = now + self.dwell_ms
    return true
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
    var num_games = size(self.items)

    # Loading, error, or no-games screen with hand-drawn basketball
    if !self.loaded || num_games == 0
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
    var now = now_ms()
    if self.browse_slide >= 0 && ns > 0
      if now < self.browse_until
        var bsl = self.slides[self.browse_slide % ns]
        gi = bsl[0]
        sub = bsl[1]
      else
        # Knob browse dwell finished: resume auto-cycling at the next slide/pinned game
        var bsl = self.slides[self.browse_slide % ns]
        var bgi = bsl[0]
        var bsub = bsl[1]
        self.browse_slide = -1
        var clen = self.auto_len()
        if clen > 0
          var target = -1
          for ci : 0 .. clen - 1
            var asl = self.auto_slide(ci)
            if asl[0] == bgi && asl[1] == bsub
              target = (ci + 1) % clen
              break
            end
          end
          if target < 0
            target = 0
            for ci : 0 .. clen - 1
              if self.auto_slide(ci)[0] > bgi
                target = ci
                break
              end
            end
          end
          self.show_ms = now - target * self.dwell_ms
          var sl = self.auto_slide(target)
          gi = sl[0]
          sub = sl[1]
        end
      end
    elif self.auto_len() > 0
      var el = now - self.show_ms
      if el < 0 el = 0 end
      var sl = self.auto_slide(int(el / self.dwell_ms))
      gi = sl[0]
      sub = sl[1]
    end

    var it = self.items[gi]

    if h < 16
      # 32x8 compact ticker
      if sub == 0
        scroll_text(0, 6, w, it[22], self.fg, self.mini_scroll_opts)
      else
        scroll_text(0, 6, w, it[23], self.fg, self.mini_scroll_opts)
      end
      return
    end

    # 52x16 layout
    if sub == 0
      # Screen 0: Game Scoreboard
      text(1, 6, it[1], it[3])
      text(1, 14, it[2], it[4])

      if it[5] != "" text(it[7], 6, it[5], it[9]) end
      if it[6] != "" text(it[8], 14, it[6], it[10]) end

      # Small white left-pointing triangle next to winning score on Final games
      if it[24] > 0 && it[25] >= 0
        var cy = it[24] == 1 ? 3 : 11
        var wx = it[25]
        pixel(wx, cy, 0xFFFFFF)
        line(wx + 1, cy - 1, wx + 1, cy + 1, 0xFFFFFF)
      end

      if it[11] >= 0
        line(it[11], 1, it[11], 13, 0x1A222C)
      end

      if it[15] == ""
        text(it[13], 10, it[12], it[14])
      else
        text(it[13], 6, it[12], it[14])
        text(it[16], 14, it[15], it[17])
      end
    else
      # Screen 1: Per-Team Top Scorers
      text(1, 6, it[1], it[3])
      text(1, 14, it[2], it[4])

      if it[20] != nil
        scroll_text(it[18], 6, it[19], it[20], self.fg, self.name_scroll_opts)
        scroll_text(it[18], 14, it[19], it[21], self.fg, self.name_scroll_opts)
      end
    end

    # Bottom row (y = 15): status-coded game pips (bright = active, dim = other)
    # Pinned (manual or crunch) = red, Live = live_c, Pregame = blue, Finished = white/slate
    if num_games > 1
      var step = num_games <= 15 ? 3 : 2
      var pw = step == 3 ? 2 : 1
      var total_w = num_games * step - 1
      var px0 = (w - total_w) / 2
      if px0 < 0 px0 = 0 end
      for pi : 0 .. num_games - 1
        var pst = self.items[pi][0]
        var ppin = self.items[pi][27]
        var pc = 0x262B33
        if pi == gi
          if ppin
            pc = 0xFF4433
          elif pst == 2
            pc = self.live_c
          elif pst == 1
            pc = 0x66CCFF
          else
            pc = 0xFFFFFF
          end
        else
          if ppin
            pc = 0x2D1513
          elif pst == 2
            pc = self.live_dim
          elif pst == 1
            pc = 0x163860
          else
            pc = 0x262B33
          end
        end
        rect_fill(px0 + pi * step, 15, pw, 1, pc)
      end
    elif num_games == 1 && self.items[0][27]
      rect_fill((w - 2) / 2, 15, 2, 1, 0xFF4433)
    end

    # Subtle stale indicator dot at top-left if 3+ refreshes failed
    if self.fails >= 3
      pixel(0, 0, 0xFF3322)
    end
  end
end

return NbaScores()
