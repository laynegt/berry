# @name    NBA Scores
# @desc    Nightly NBA live score ticker with per-game top scorers from ESPN
# @author  Antigravity
# @version 1.6
# @config  every     number "Refresh"       default=60 min=15 max=300 unit=s help="How often to fetch live scores"
# @config  dwell     number "Screen time"   default=4 min=2 max=15 unit=s help="Seconds per score or top-scorers screen"
# @config  filter    select "Games"         default=all options=all,live,final help="Show all games, live only, or finals only"
# @config  smart     bool   "Smart priority" default=true help="Weight urgent, close, and live games higher (off = equal round-robin)"
# @config  fav       text   "Favorite team" default="" maxlen=16 help="Optional 3-letter team code to prioritize (e.g. BOS, LAL)"
# @config  pregame   select "Pregame info"  default="W/L records" options="W/L records,odds/TV" help="Show W/L records or away spread and national TV/streaming pregame"
# @config  lead_freq select "Top scorers"   default=alt options=alt,always,off help="Show top scorers every other appearance, every time, or off"
# @config  time_fmt  select "Time format"   default=12-hour options=12-hour,24-hour help="Time format for tipoff times"
# @config  dec_sep   select "Decimal separator"  default=period options=period,comma help="Decimal separator for pregame averages"
# @config  hide_idle bool   "Hide if empty" default=false help="Skip app in rotation when no games match"
# @config  feed_url  text   "Feed URL"      default="https://site.api.espn.com/apis/site/v2/sports/basketball/nba/scoreboard" group="Advanced" help="ESPN NBA scoreboard JSON endpoint"

import string

class NbaScores
  var url, period, dwell_ms, filter, smart, fav, pregame, lead_freq, time24, dec_sep, hide_idle
  var live_c, live_dim, lead_c, fg
  var http_opts, name_scroll_opts, mini_scroll_opts, team_cols, abbr_fix, tv_short
  var ticks, in_flight, loaded, fails, last_err, err_str, empty_str, has_urgent
  var items, slides, total_w
  var cur_gi, cur_sub, cur_key, show_lead, step_ms
  var pinned, credits, lead_flip, prev_gst, final_ms

  def init()
    var u = store.get("feed_url")
    if u == nil || u == ""
      u = "https://site.api.espn.com/apis/site/v2/sports/basketball/nba/scoreboard"
    end
    self.url = u

    self.period = max(15, int(store.get("every")))
    self.dwell_ms = max(2, int(store.get("dwell"))) * 1000
    self.filter = store.get("filter")
    self.smart = store.get("smart")

    self.abbr_fix = {
      "GS": "GSW", "NY": "NYK", "NO": "NOP",
      "SA": "SAS", "UTAH": "UTA", "WSH": "WAS"
    }
    self.tv_short = {
      "PRIME VIDEO": "PRIME",
      "AMAZON PRIME": "PRIME",
      "NBA TV": "NBATV",
      "PEACOCK": "PCOCK",
      "TELEMUNDO": "TLMD"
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

    self.pregame = store.get("pregame") # "W/L records" or "odds/TV"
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
    self.has_urgent = false
    if self.filter == "live"
      self.empty_str = "NO LIVE"
    elif self.filter == "final"
      self.empty_str = "NO FINALS"
    else
      self.empty_str = "NO GAMES"
    end

    self.items = []
    self.slides = []
    self.total_w = 0
    self.cur_gi = -1
    self.cur_sub = 0
    self.cur_key = ""
    self.show_lead = false
    self.step_ms = now_ms()
    self.pinned = {}
    self.credits = {}
    self.lead_flip = {}
    self.prev_gst = {}
    self.final_ms = {}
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
    var any_urgent = false
    var now = now_ms()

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

      # Track live -> final transitions so fresh Finals keep Normal weight for 10 min
      var mkey = tris[0] + "@" + tris[1]
      var is_fresh_fin = false
      if gst == 3
        if self.prev_gst.find(mkey, 0) == 2
          self.final_ms[mkey] = now
        end
        var fms = self.final_ms.find(mkey)
        if fms != nil && (now - fms) < 600000
          is_fresh_fin = true
        end
      elif self.final_ms.find(mkey) != nil
        self.final_ms.remove(mkey)
      end

      # Compute Option A base weight (2x integer scale for 1.0 / 2.0 / 3.0 / 3.5 / 4.0 ratios):
      #   8 (4.0x) Urgent : OT (period >= 5), or Q4 <= 3:00 within 8 pts
      #   7 (3.5x) Pinned : manual pin floor (applied in recompute_weights; > High, < Urgent)
      #   6 (3.0x) High   : competitive Q4 (diff <= 12), close Q3 (diff <= 8), or live favorite
      #   4 (2.0x) Normal : active live Q1-Q4 (non-blowout, non-halftime), or fresh Final (<10m)
      #   2 (1.0x) Low    : blowout (Q4 >=20 or Q3 >=25), halftime, older Final, or Pregame
      var is_fav = (self.fav != "" && (tris[0] == self.fav || tris[1] == self.fav))
      var diff = scs[0] - scs[1]
      if diff < 0 diff = -diff end
      var is_urgent = false
      if gst == 2 && (period >= 5 || (period == 4 && clk_s >= 0 && clk_s <= 180.0 && diff <= 8))
        is_urgent = true
      end
      var base_w = 2
      if self.smart
        if is_urgent
          base_w = 8
        elif gst == 2
          var is_half = string.find(sdet, "HALF") >= 0
          var is_blow = (period == 4 && diff >= 20) || (period == 3 && diff >= 25)
          if is_half
            base_w = 2
          elif is_fav || (period == 4 && diff <= 12) || (period == 3 && diff <= 8)
            base_w = 6
          elif is_blow
            base_w = 2
          else
            base_w = 4
          end
        elif gst == 3 && is_fresh_fin
          base_w = 4
        else
          base_w = 2
        end
      end
      if is_urgent any_urgent = true end

      # Pregame extras: away team point spread and first national TV/streaming network
      var a_odds = ""
      var nat_tv = ""
      if gst == 1
        var bi = string.find(body, "\"broadcasts\":[", st_i)
        if bi >= 0 && bi < endp
          var bend = string.find(body, "\"format\":{", bi)
          if bend < 0 || bend > endp
            bend = string.find(body, "\"geoBroadcasts\":[", bi)
          end
          if bend < 0 || bend > endp
            bend = bi + 800
            if bend > endp bend = endp end
          end
          var ni = string.find(body, "\"market\":\"national\"", bi)
          if ni >= 0 && ni < bend
            nat_tv = self.jstr(body, "\"names\":[\"", ni, bend)
          end
        end

        var oi = string.find(body, "\"odds\":[", st_i)
        if oi >= 0 && oi < endp
          var psi = string.find(body, "\"pointSpread\":{", oi)
          if psi >= 0 && psi < endp
            var ps_end = string.find(body, "\"total\":{", psi)
            if ps_end < 0 || ps_end > endp ps_end = endp end
            var pai = string.find(body, "\"away\":{", psi)
            if pai >= 0 && pai < ps_end
              var p_end = pai + 240
              if p_end > ps_end p_end = ps_end end
              var ci_c = string.find(body, "\"close\":{", pai)
              var lo_l = (ci_c >= 0 && ci_c < p_end) ? ci_c : pai
              a_odds = self.jstr(body, "\"line\":\"", lo_l, p_end)
            end
          end
          if a_odds == ""
            var o_end = oi + 500
            if o_end > endp o_end = endp end
            var o_slice = body[oi .. o_end - 1]
            var spm = re.search("\"spread\":(-?[0-9.]+)", o_slice)
            if spm != nil
              var sp = num(spm[1])
              if sp != nil
                var asp = -sp
                if asp == 0
                  a_odds = "PK"
                elif asp > 0
                  a_odds = "+" + str(asp)
                else
                  a_odds = str(asp)
                end
              end
            end
          end
        end
      end

      var rec = [
        gst, tris[0], tris[1], scs[0], scs[1], recs[0], recs[1],
        sdet, period, dclk,
        lnames[0], lpts[0], llines[0],
        lnames[1], lpts[1], llines[1],
        base_w, is_urgent, a_odds, nat_tv
      ]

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

    # Keep all games in the ordered list so row-15 pips always stay visible
    var ordered = []
    for r : b_fav if size(ordered) < 16 ordered.push(r) end end
    for r : b_live if size(ordered) < 16 ordered.push(r) end end
    for r : b_fin if size(ordered) < 16 ordered.push(r) end end
    for r : b_pre if size(ordered) < 16 ordered.push(r) end end

    self.has_urgent = any_urgent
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
      var base_w = r[16]
      var is_urg = r[17]
      var a_odds = r[18]
      var nat_tv = r[19]
      var key = a_tri + "@" + h_tri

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
        st_top_c = is_urg ? 0xFF5533 : self.live_c
        st_bot_c = is_urg ? 0xFFE082 : 0xC8FFD8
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

      # Score / record / odds+TV strings and colors
      var a_val = ""
      var h_val = ""
      var a_val_c = self.fg
      var h_val_c = self.fg
      if gst == 1
        if self.pregame == "odds/TV"
          if a_odds != ""
            a_val = string.toupper(a_odds)
            if self.dec_sep == "comma"
              a_val = string.replace(a_val, ".", ",")
            end
          end
          if nat_tv != ""
            var tv_up = string.toupper(nat_tv)
            h_val = self.tv_short.find(tv_up, tv_up)
          end
          a_val_c = dim_c
          h_val_c = self.lead_c
        else
          a_val = a_rec
          h_val = h_rec
          a_val_c = dim_c
          h_val_c = dim_c
        end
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
      if gst == 1 && self.pregame == "odds/TV" && max(a_vw, h_vw) <= (score_r - 1) - (tri_end + 1)
        score_r -= 1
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
          elif self.pregame == "odds/TV"
            # Drop divider and trim any overly long TV network name independently
            div_x = -1
            score_r = sx - 1
            var avail = score_r - (tri_end + 1)
            if a_vw > avail
              a_val = ""
              a_vw = 0
            end
            while h_val != "" && h_vw > avail
              h_val = size(h_val) > 1 ? h_val[0 .. size(h_val) - 2] : ""
              h_vw = h_val != "" ? text_ink_width(h_val) : 0
            end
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
        if self.pregame == "odds/TV"
          if a_val != "" mini_score.push([" " + a_val, dim_c]) end
          if h_val != "" mini_score.push([" " + h_val, self.lead_c]) end
        end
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
        win, win_x, # 24..25
        base_w, false, base_w, key, has_lead # 26=base_w, 27=is_pin, 28=eff_w, 29=key, 30=has_lead
      ])

      slides.push([i, 0])
      if has_lead
        slides.push([i, 1])
      end
    end

    self.items = items # all games (kept so row-15 pips always stay visible)
    self.slides = slides # all slides for manual knob stepping

    # Prune per-matchup scheduler state to games currently on the slate
    var kept_pins = {}
    var kept_cred = {}
    var kept_flip = {}
    var kept_prev = {}
    var kept_fin = {}
    var c_sum = 0
    for idx : 0 .. n - 1
      var it = items[idx]
      var k = it[29]
      if self.pinned.find(k) == true kept_pins[k] = true end
      var cv = self.credits.find(k, 0)
      kept_cred[k] = cv
      c_sum += cv
      if self.lead_flip.find(k) != nil kept_flip[k] = self.lead_flip[k] end
      kept_prev[k] = it[0]
      if self.final_ms.find(k) != nil kept_fin[k] = self.final_ms[k] end
    end
    # Re-center credits around 0 so newly added games start on fair footing
    if n > 0
      var c_avg = c_sum / n
      if c_avg != 0
        for idx : 0 .. n - 1
          var k = items[idx][29]
          kept_cred[k] = kept_cred[k] - c_avg
        end
      end
    end
    self.pinned = kept_pins
    self.credits = kept_cred
    self.lead_flip = kept_flip
    self.prev_gst = kept_prev
    self.final_ms = kept_fin
    self.recompute_weights()

    # Keep the currently displayed game on screen across background refreshes
    var found_gi = -1
    if self.cur_key != ""
      for idx : 0 .. n - 1
        if items[idx][29] == self.cur_key
          found_gi = idx
          break
        end
      end
    end
    if found_gi >= 0
      self.cur_gi = found_gi
      if self.cur_sub == 1 && !items[found_gi][30]
        self.cur_sub = 0
        self.show_lead = false
      end
    else
      self.cur_gi = -1
      self.advance_sched(now_ms())
    end
  end

  # Apply manual pin floor (weight = 7, strictly above High=6 and below Urgent=8)
  # and refresh total_w for the credit scheduler.
  def recompute_weights()
    var n = size(self.items)
    var tw = 0
    for i : 0 .. n - 1
      var it = self.items[i]
      var pin = self.pinned.find(it[29]) == true
      var ew = it[26]
      if pin && ew < 7 ew = 7 end
      it[27] = pin
      it[28] = ew
      tw += ew
    end
    self.total_w = tw
  end

  # Decide whether this appearance of game `it` should follow Score with Top Scorers
  def want_lead(it)
    if !it[30] return false end
    if self.lead_freq == "always" return true end
    if self.lead_freq == "off" return false end
    # "alt": alternate per appearance of each matchup
    var k = it[29]
    var f = self.lead_flip.find(k, 0)
    self.lead_flip[k] = 1 - f
    return f == 1
  end

  # Option A: Smooth Weighted Round-Robin (credit scheduler).
  # Every game earns its effective weight per step; the highest-credit game is
  # shown next and pays total_w, giving exact proportional airtime with smooth
  # spacing and zero starvation. Ties break in circular order after cur_gi.
  def advance_sched(now)
    var n = size(self.items)
    if n == 0
      self.cur_gi = -1
      self.cur_sub = 0
      self.cur_key = ""
      self.show_lead = false
      self.step_ms = now
      return
    end
    if n == 1
      var it = self.items[0]
      self.cur_gi = 0
      self.cur_sub = 0
      self.cur_key = it[29]
      self.show_lead = self.want_lead(it)
      self.step_ms = now
      return
    end

    var start = self.cur_gi >= 0 ? (self.cur_gi + 1) % n : 0
    var best = start
    var best_c = -1000000000
    for off : 0 .. n - 1
      var i = (start + off) % n
      var it = self.items[i]
      var k = it[29]
      var c = self.credits.find(k, 0) + it[28]
      self.credits[k] = c
      if c > best_c
        best_c = c
        best = i
      end
    end

    var win_it = self.items[best]
    var win_k = win_it[29]
    self.credits[win_k] = self.credits.find(win_k, 0) - self.total_w

    self.cur_gi = best
    self.cur_sub = 0
    self.cur_key = win_k
    self.show_lead = self.want_lead(win_it)
    self.step_ms = now
  end

  # Called when the current slide's dwell_ms expires
  def on_dwell_done(now)
    if self.cur_sub == 0 && self.show_lead && self.cur_gi >= 0 && self.cur_gi < size(self.items) && self.items[self.cur_gi][30]
      self.cur_sub = 1
      self.step_ms = now
      return
    end
    self.advance_sched(now)
  end

  def loop()
    if self.ticks <= 0
      self.ticks = self.has_urgent ? min(self.period, 15) : self.period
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
    var mult = self.lead_freq == "always" ? 2 : 1
    var total = n * mult * self.dwell_ms
    if total > 180000 total = 180000 end
    return total
  end

  def on_show()
    var now = now_ms()
    if size(self.items) > 0
      self.advance_sched(now)
    else
      self.step_ms = now
    end
  end

  def on_hide()
  end

  # TC002 knob navigation:
  # - press: toggle manual pin on the currently shown game (lifts its scheduler
  #          weight floor to 7: above High=6, below Urgent=8) and hold for dwell_ms.
  # - left / right: step directly through all slides (every game's score & top
  #                 scorers); after dwell_ms, weighted scheduling resumes.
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
    if self.cur_gi < 0 || self.cur_gi >= n
      self.advance_sched(now)
    end

    if event == "press"
      var it = self.items[self.cur_gi]
      var k = it[29]
      if self.pinned.find(k) == true
        self.pinned.remove(k)
      else
        self.pinned[k] = true
        # Lift negative credit to 0 so a newly pinned game returns promptly
        if self.credits.find(k, 0) < 0
          self.credits[k] = 0
        end
      end
      self.recompute_weights()
      self.step_ms = now
      return true
    end

    # Rotate left / right across ALL slides (pinned and non-pinned)
    var cur_si = 0
    for si : 0 .. ns - 1
      if self.slides[si][0] == self.cur_gi && self.slides[si][1] == self.cur_sub
        cur_si = si
        break
      end
    end
    var next_si = event == "right" ? (cur_si + 1) % ns : (cur_si + ns - 1) % ns
    var nsl = self.slides[next_si]
    self.cur_gi = nsl[0]
    self.cur_sub = nsl[1]
    self.cur_key = self.items[self.cur_gi][29]
    self.show_lead = false
    self.step_ms = now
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

    # Advance credit scheduler when current slide's dwell expires
    var now = now_ms()
    if self.cur_gi < 0 || self.cur_gi >= num_games
      self.advance_sched(now)
    elif now - self.step_ms >= self.dwell_ms
      self.on_dwell_done(now)
    end
    var gi = self.cur_gi
    var sub = self.cur_sub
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
    # Manually pinned = red, Live = live_c, Pregame = blue, Finished = white/slate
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
