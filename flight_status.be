# @name    Flight Status
# @desc    Live flight status, route progress, times, gates, and airborne telemetry via FlightStats
# @author  Antigravity
# @version 1.0
# @config  flight   text   "Flight"       default="AA100" maxlen=10 help="Flight number (e.g. AA100, MX 1515, B6 123, MXY 1515)"
# @config  date     text   "Date"         maxlen=10 hint="YYYY-MM-DD (blank=today)" help="Leave blank for today (auto-checks nearby days)"
# @config  every    number "Refresh"      default=120 min=30 max=900 unit=s help="How often to refresh flight status"
# @config  dwell    number "View time"    default=5 min=2 max=15 unit=s help="Seconds per view on 52x16 panels"
# @config  time_fmt select "Time format"  default=12-hour options=12-hour,24-hour help="Time format for departure and arrival"
# @config  alt_unit select "Units"        default=imperial options=imperial,metric help="Altitude and speed units while airborne"
# @config  accent   color  "Accent color" default=#38BDF8 group="Colors" help="Flight number and airplane accent color"

import string

class FlightStatus
  var carrier, api_carrier, flt_num, flt_code, cfg_y, cfg_m, cfg_d, has_cfg_date
  var period, dwell_ms, time24, metric, accent, fg
  var http_opts, scroll_opts, mini_opts
  var ticks, in_flight, loaded, fails, err_str, probe_step, ui_tick
  var view, step_ms

  # Parsed flight data
  var st_kind, st_col, st_word, st_desc, delay_m, phase
  var dep_iata, arr_iata, div_iata
  var dep_time, dep_tz, dep_act, dep_term, dep_gate
  var arr_time, arr_tz, arr_act, arr_term, arr_gate, arr_bag
  var equip, dur_str, spd_mph, alt_ft
  var dep_s2020, arr_s2020, pct, rem_min, to_dep_min

  # Precomputed 52x16 layout fields (zero allocations in draw)
  var badge_str, badge_x, arr_x
  var v1_r1_txt, v1_r1_x, v1_r1_c, v1_r2_txt, v1_r2_x, v1_r2_c
  var v2_r1_txt, v2_r1_x, v2_r1_c, v2_r1_sc
  var v2_r2_txt, v2_r2_x, v2_r2_c, v2_r2_sc
  # Precomputed 32x8 scrolling ticker
  var mini_runs

  def init()
    self.carrier = ""
    self.api_carrier = ""
    self.flt_num = ""
    self.flt_code = ""
    # Reassigned IATA codes where FlightStats files the active airline under its FS/ICAO code
    var fs_alias = {"MX": "MXY", "XE": "JSX", "OG": "FPY"}
    var raw_f = store.get("flight")
    if type(raw_f) == "string"
      var uf = string.toupper(raw_f)
      var fm = re.search("^\\s*([A-Z][A-Z][A-Z])[ -]*0*([1-9]\\d*)\\s*$", uf)
      if fm == nil
        fm = re.search("^\\s*([A-Z0-9][A-Z0-9]\\*?)[ -]*0*([1-9]\\d*)\\s*$", uf)
      end
      if fm != nil
        self.carrier = fm[1]
        self.api_carrier = fs_alias.find(self.carrier, self.carrier)
        self.flt_num = fm[2]
        self.flt_code = self.carrier + self.flt_num
      end
    end

    self.has_cfg_date = false
    self.cfg_y = 0
    self.cfg_m = 0
    self.cfg_d = 0
    var raw_d = store.get("date")
    if type(raw_d) == "string" && raw_d != ""
      var dm = re.search("(\\d\\d\\d\\d)-(\\d\\d?)-(\\d\\d?)", raw_d)
      if dm != nil
        self.cfg_y = int(num(dm[1], 0))
        self.cfg_m = int(num(dm[2], 0))
        self.cfg_d = int(num(dm[3], 0))
        if self.cfg_y >= 2020 && self.cfg_m >= 1 && self.cfg_m <= 12 && self.cfg_d >= 1 && self.cfg_d <= 31
          self.has_cfg_date = true
        end
      end
    end

    self.period = max(30, int(store.get("every")))
    self.dwell_ms = max(2, int(store.get("dwell"))) * 1000
    self.time24 = store.get("time_fmt") == "24-hour"
    self.metric = store.get("alt_unit") == "metric"
    self.accent = store.get("accent")
    if self.accent == nil self.accent = 0x38BDF8 end
    self.fg = settings.get("textColor")
    if self.fg == nil self.fg = 0xFFFFFF end

    self.http_opts = {"cap": 5632, "timeout": 15}
    self.scroll_opts = {"mode": "wrap", "speed": 90, "holdMs": 700, "gap": 12, "repeat": 0}
    self.mini_opts = {"mode": "wrap", "speed": 100, "holdMs": 450, "gap": 12, "repeat": 1}

    self.ticks = 0
    self.in_flight = false
    self.loaded = false
    self.fails = 0
    self.err_str = self.flt_code == "" ? "SET FLT" : ""
    self.probe_step = 0
    self.ui_tick = 0
    self.view = 0
    self.step_ms = now_ms()

    self.st_kind = 0
    self.st_col = self.accent
    self.st_word = ""
    self.st_desc = ""
    self.delay_m = 0
    self.phase = ""
    self.dep_iata = "---"
    self.arr_iata = "---"
    self.div_iata = ""
    self.dep_time = ""
    self.dep_tz = ""
    self.dep_act = false
    self.dep_term = ""
    self.dep_gate = ""
    self.arr_time = ""
    self.arr_tz = ""
    self.arr_act = false
    self.arr_term = ""
    self.arr_gate = ""
    self.arr_bag = ""
    self.equip = ""
    self.dur_str = ""
    self.spd_mph = -1
    self.alt_ft = -1
    self.dep_s2020 = nil
    self.arr_s2020 = nil
    self.pct = 0
    self.rem_min = -1
    self.to_dep_min = -1

    self.badge_str = ""
    self.badge_x = 0
    self.arr_x = 0
    self.v1_r1_txt = ""
    self.v1_r1_x = 0
    self.v1_r1_c = self.fg
    self.v1_r2_txt = ""
    self.v1_r2_x = 0
    self.v1_r2_c = self.fg
    self.v2_r1_txt = ""
    self.v2_r1_x = 1
    self.v2_r1_c = self.fg
    self.v2_r1_sc = false
    self.v2_r2_txt = ""
    self.v2_r2_x = 1
    self.v2_r2_c = self.fg
    self.v2_r2_sc = false
    self.mini_runs = [[self.flt_code == "" ? "SET FLIGHT" : self.flt_code + " ...", self.accent]]
  end

  def jstr(s, needle, lo, hi)
    var i = string.find(s, needle, lo)
    if i < 0 || i >= hi return "" end
    var vs = i + size(needle)
    var ve = string.find(s, "\"", vs)
    if ve < 0 || ve > hi return "" end
    return vs < ve ? s[vs .. ve - 1] : ""
  end

  def iso_to_s2020(iso)
    var m = re.search("(\\d\\d\\d\\d)-(\\d\\d)-(\\d\\d)T(\\d\\d):(\\d\\d):(\\d\\d)", iso)
    if m == nil return nil end
    var yr = int(num(m[1], 0))
    var mo = int(num(m[2], 0))
    var dy = int(num(m[3], 0))
    var hh = int(num(m[4], 0))
    var mi = int(num(m[5], 0))
    var ss = int(num(m[6], 0))
    if mo <= 2
      yr -= 1
    end
    var era = yr / 400
    var yoe = yr - era * 400
    var doy = (153 * (mo + (mo > 2 ? -3 : 9)) + 2) / 5 + dy - 1
    var doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
    var days = era * 146097 + doe - 719468 - 18262
    return days * 86400 + hh * 3600 + mi * 60 + ss
  end

  def fetch_date(yr, mo, dy)
    var url = "https://www.flightstats.com/v2/api-next/flight-tracker/" +
              self.api_carrier + "/" + self.flt_num + "/" +
              string.format("%04d/%02d/%02d", yr, mo, dy)
    self.in_flight = true
    var id = http.get(url, / b, st -> self.on_body(b, st), self.http_opts)
    if id == nil
      self.in_flight = false
    end
  end

  def fetch_probe(step)
    self.probe_step = step
    if self.has_cfg_date
      self.fetch_date(self.cfg_y, self.cfg_m, self.cfg_d)
      return
    end
    var yr = year()
    var mo = month()
    var dy = day()
    if yr < 2020 return end
    var delta = 0
    if step == 1
      delta = -1
    elif step == 2
      delta = 1
    end
    if delta != 0
      dy += delta
      var ml = [31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
      if dy < 1
        mo -= 1
        if mo < 1
          mo = 12
          yr -= 1
        end
        var dm = ml[mo - 1]
        if mo == 2 && ((yr % 4 == 0 && yr % 100 != 0) || yr % 400 == 0) dm = 29 end
        dy = dm
      else
        var dm = ml[mo - 1]
        if mo == 2 && ((yr % 4 == 0 && yr % 100 != 0) || yr % 400 == 0) dm = 29 end
        if dy > dm
          dy = 1
          mo += 1
          if mo > 12
            mo = 1
            yr += 1
          end
        end
      end
    end
    self.fetch_date(yr, mo, dy)
  end

  def on_body(body, status)
    self.in_flight = false
    if body == nil || status != 200
      self.fails += 1
      self.err_str = status > 0 ? "HTTP " + str(status) : "OFFLINE"
      if !self.loaded
        self.mini_runs = [[self.flt_code + " " + self.err_str, 0xFF4433]]
      end
      return
    end

    var blen = size(body)
    if string.find(body, "\"flightId\":", 0) < 0
      # No flight on this date: in auto mode try yesterday (-1), then tomorrow (+1)
      if !self.has_cfg_date && self.probe_step < 2
        self.fetch_probe(self.probe_step + 1)
        return
      end
      self.fails += 1
      self.err_str = "NO FLT"
      if !self.loaded
        self.mini_runs = [[self.flt_code + " NOT FOUND", 0xFFB300]]
      end
      return
    end

    # Section offsets inside the JSON payload
    var i_note = string.find(body, "\"flightNote\":{", 0)
    var i_sched = string.find(body, "\"schedule\":{", 0)
    var i_stat = string.find(body, "\"status\":{", 0)
    var i_hdr = string.find(body, "\"resultHeader\":{", 0)
    var i_dep = string.find(body, "\"departureAirport\":{", 0)
    var i_arr = string.find(body, "\"arrivalAirport\":{", 0)
    var i_div = string.find(body, "\"divertedAirport\":", 0)
    var i_info = string.find(body, "\"additionalFlightInfo\":{", 0)
    var i_pos = string.find(body, "\"positions\":[{", 0)

    # Flight note & phase
    var canceled = false
    var ph = ""
    if i_note >= 0
      var ne = i_sched > i_note ? i_sched : min(i_note + 450, blen)
      var ci = string.find(body, "\"canceled\":true", i_note)
      canceled = ci >= 0 && ci < ne
      ph = string.toupper(self.jstr(body, "\"phase\":\"", i_note, ne))
    end
    self.phase = ph

    # Status block
    var scode = "S"
    var sword = "SCHEDULED"
    var sdesc = ""
    var scol = "green"
    var diverted = false
    var dly = 0
    if i_stat >= 0
      var se = i_hdr > i_stat ? i_hdr : min(i_stat + 500, blen)
      var sc = self.jstr(body, "\"statusCode\":\"", i_stat, se)
      if sc != "" scode = sc end
      var sw = self.jstr(body, "\"status\":\"", i_stat, se)
      if sw != "" sword = string.toupper(sw) end
      sdesc = string.toupper(self.jstr(body, "\"statusDescription\":\"", i_stat, se))
      var cl = self.jstr(body, "\"color\":\"", i_stat, se)
      if cl != "" scol = cl end
      var di = string.find(body, "\"diverted\":true", i_stat)
      diverted = di >= 0 && di < se
      var dsi = string.find(body, "\"delayStatus\":{", i_stat)
      if dsi >= 0 && dsi < se
        var dm = re.search("\"minutes\":(\\d+)", body[dsi .. se - 1])
        if dm != nil dly = int(num(dm[1], 0)) end
      end
    end
    self.delay_m = dly
    self.st_word = sword
    self.st_desc = sdesc

    if canceled || scode == "C"
      self.st_kind = 4
      self.st_col = 0xFF3B30
    elif diverted || scode == "D" || scode == "R"
      self.st_kind = 5
      self.st_col = 0xFF6B2B
    elif scode == "L"
      self.st_kind = 3
      self.st_col = (dly >= 60 || scol == "red") ? 0xFF5252 : (dly >= 15 || scol == "yellow" ? 0xFFB300 : 0x00E676)
    elif scode == "A"
      self.st_kind = 2
      self.st_col = (dly >= 60 || scol == "red") ? 0xFF5252 : (dly >= 15 || scol == "yellow" ? 0xFFB300 : 0x00E676)
    else
      self.st_kind = 1
      self.st_col = (dly >= 60 || scol == "red") ? 0xFF5252 : (dly >= 15 || scol == "yellow" ? 0xFFB300 : 0x00E676)
    end

    # UTC departure/arrival timestamps for live progress and ETA
    self.dep_s2020 = nil
    self.arr_s2020 = nil
    if i_sched >= 0
      var sche = i_stat > i_sched ? i_stat : min(i_sched + 900, blen)
      var gi = string.find(body, "\"graphXAxis\":{", i_sched)
      var slo = (gi >= 0 && gi < sche) ? gi : i_sched
      var d_utc = self.jstr(body, "\"depUTC\":\"", slo, sche)
      var a_utc = self.jstr(body, "\"arrUTC\":\"", slo, sche)
      if d_utc == "" d_utc = self.jstr(body, "\"estimatedActualDepartureUTC\":\"", i_sched, sche) end
      if a_utc == "" a_utc = self.jstr(body, "\"estimatedActualArrivalUTC\":\"", i_sched, sche) end
      if d_utc != "" self.dep_s2020 = self.iso_to_s2020(d_utc) end
      if a_utc != "" self.arr_s2020 = self.iso_to_s2020(a_utc) end
    end

    # Departure airport block
    var dp_i = "---"
    var dp_t = ""
    var dp_tz = ""
    var dp_act = false
    var dp_tm = ""
    var dp_gt = ""
    if i_dep >= 0
      var de = i_arr > i_dep ? i_arr : min(i_dep + 650, blen)
      var ia = self.jstr(body, "\"iata\":\"", i_dep, de)
      if ia != "" dp_i = string.toupper(ia) end
      dp_tm = string.toupper(self.jstr(body, "\"terminal\":\"", i_dep, de))
      dp_gt = string.toupper(self.jstr(body, "\"gate\":\"", i_dep, de))
      var ea = string.find(body, "\"estimatedActual\":{", i_dep)
      var sc = string.find(body, "\"scheduled\":{", i_dep)
      var tb = (ea >= 0 && ea < de) ? ea : sc
      if tb >= 0 && tb < de
        var ttl = self.jstr(body, "\"title\":\"", tb, de)
        dp_act = ttl == "Actual"
        var t24 = self.jstr(body, "\"time24\":\"", tb, de)
        var t12 = self.jstr(body, "\"time\":\"", tb, de)
        var ap = self.jstr(body, "\"ampm\":\"", tb, de)
        dp_tz = string.toupper(self.jstr(body, "\"timezone\":\"", tb, de))
        if t24 == "" && t12 == "" && sc >= 0 && sc < de && tb != sc
          t24 = self.jstr(body, "\"time24\":\"", sc, de)
          t12 = self.jstr(body, "\"time\":\"", sc, de)
          ap = self.jstr(body, "\"ampm\":\"", sc, de)
          dp_tz = string.toupper(self.jstr(body, "\"timezone\":\"", sc, de))
        end
        if self.time24
          dp_t = t24 != "" ? t24 : t12
        else
          dp_t = t12 != "" ? t12 + (size(ap) > 0 ? ap[0] : "") : t24
        end
      end
    end
    self.dep_iata = dp_i
    self.dep_time = dp_t
    self.dep_tz = dp_tz
    self.dep_act = dp_act
    self.dep_term = dp_tm
    self.dep_gate = dp_gt

    # Arrival airport block
    var ar_i = "---"
    var ar_t = ""
    var ar_tz = ""
    var ar_act = false
    var ar_tm = ""
    var ar_gt = ""
    var ar_bg = ""
    if i_arr >= 0
      var ae = i_div > i_arr ? i_div : (i_info > i_arr ? i_info : min(i_arr + 650, blen))
      var ia = self.jstr(body, "\"iata\":\"", i_arr, ae)
      if ia != "" ar_i = string.toupper(ia) end
      ar_tm = string.toupper(self.jstr(body, "\"terminal\":\"", i_arr, ae))
      ar_gt = string.toupper(self.jstr(body, "\"gate\":\"", i_arr, ae))
      ar_bg = string.toupper(self.jstr(body, "\"baggage\":\"", i_arr, ae))
      var ea = string.find(body, "\"estimatedActual\":{", i_arr)
      var sc = string.find(body, "\"scheduled\":{", i_arr)
      var tb = (ea >= 0 && ea < ae) ? ea : sc
      if tb >= 0 && tb < ae
        var ttl = self.jstr(body, "\"title\":\"", tb, ae)
        ar_act = ttl == "Actual"
        var t24 = self.jstr(body, "\"time24\":\"", tb, ae)
        var t12 = self.jstr(body, "\"time\":\"", tb, ae)
        var ap = self.jstr(body, "\"ampm\":\"", tb, ae)
        ar_tz = string.toupper(self.jstr(body, "\"timezone\":\"", tb, ae))
        if t24 == "" && t12 == "" && sc >= 0 && sc < ae && tb != sc
          t24 = self.jstr(body, "\"time24\":\"", sc, ae)
          t12 = self.jstr(body, "\"time\":\"", sc, ae)
          ap = self.jstr(body, "\"ampm\":\"", sc, ae)
          ar_tz = string.toupper(self.jstr(body, "\"timezone\":\"", sc, ae))
        end
        if self.time24
          ar_t = t24 != "" ? t24 : t12
        else
          ar_t = t12 != "" ? t12 + (size(ap) > 0 ? ap[0] : "") : t24
        end
      end
    end
    self.arr_iata = ar_i
    self.arr_time = ar_t
    self.arr_tz = ar_tz
    self.arr_act = ar_act
    self.arr_term = ar_tm
    self.arr_gate = ar_gt
    self.arr_bag = ar_bg

    # Diverted airport (if any)
    self.div_iata = ""
    if i_div >= 0 && diverted
      var dve = i_info > i_div ? i_info : min(i_div + 350, blen)
      self.div_iata = string.toupper(self.jstr(body, "\"iata\":\"", i_div, dve))
    end

    # Equipment & duration
    self.equip = ""
    self.dur_str = ""
    if i_info >= 0
      var ie = min(i_info + 300, blen)
      self.equip = string.toupper(self.jstr(body, "\"iata\":\"", i_info, ie))
      var du = string.toupper(self.jstr(body, "\"flightDuration\":\"", i_info, ie))
      if du != ""
        # Compact "7H 20M" -> "7H20M"
        var dum = re.search("(\\d+H)\\s*(\\d+M)", du)
        self.dur_str = dum != nil ? dum[1] + dum[2] : du
      end
    end

    # Latest airborne speed & altitude (first object in positions array)
    self.spd_mph = -1
    self.alt_ft = -1
    if i_pos >= 0 && self.st_kind == 2
      var pe = min(i_pos + 220, blen)
      var psl = body[i_pos .. pe - 1]
      var sm = re.search("\"speedMph\":(\\d+)", psl)
      var am = re.search("\"altitudeFt\":(-?\\d+)", psl)
      if sm != nil self.spd_mph = int(num(sm[1], -1)) end
      if am != nil self.alt_ft = int(num(am[1], -1)) end
    end

    self.loaded = true
    self.fails = 0
    self.err_str = ""
    self.build_ui()
  end

  def fmt_dur(mins)
    if mins < 0 return "" end
    if mins < 60 return str(mins) + "M" end
    var h = mins / 60
    var rm = mins % 60
    if rm == 0 return str(h) + "H" end
    return str(h) + "H" + (rm < 10 ? "0" : "") + str(rm)
  end

  def fmt_gate(term, gate)
    var s = ""
    if term != ""
      s = size(term) <= 2 ? "T" + term : term
    end
    if gate != ""
      if s != "" s += " " end
      var g0 = gate[0]
      if g0 >= "0" && g0 <= "9"
        s += "G" + gate
      else
        s += gate
      end
    end
    return s
  end

  def build_ui()
    var w = width()
    var ems = epoch_ms()

    # Live progress & ETA / departure countdown from UTC timestamps
    self.pct = self.st_kind == 3 ? 100 : 0
    self.rem_min = -1
    self.to_dep_min = -1
    if ems > 0 && self.dep_s2020 != nil && self.arr_s2020 != nil
      var now_s = int(ems / 1000) - 1577836800
      if self.st_kind == 2
        var span = self.arr_s2020 - self.dep_s2020
        if span > 0
          self.pct = clamp((now_s - self.dep_s2020) * 100 / span, 0, 100)
        end
        self.rem_min = max(0, (self.arr_s2020 - now_s + 59) / 60)
      elif self.st_kind == 1 && self.dep_s2020 > now_s
        self.to_dep_min = (self.dep_s2020 - now_s + 59) / 60
      end
    end

    # View 0 top-right status badge (auto-shortened if flight code is wide)
    var flt_w = text_ink_width(self.flt_code)
    var dly_tag = self.delay_m >= 15 ? "+" + self.fmt_dur(self.delay_m) : ""
    var long_b = ""
    var short_b = ""
    if self.st_kind == 4
      long_b = "CANCELED"
      short_b = "CANC"
    elif self.st_kind == 5
      long_b = self.div_iata != "" ? "DIV " + self.div_iata : "DIVERT"
      short_b = "DIV"
    elif self.st_kind == 3
      long_b = dly_tag != "" ? "LND" + dly_tag : "LANDED"
      short_b = "LAND"
    elif self.st_kind == 2
      long_b = dly_tag != "" ? dly_tag : "IN AIR"
      short_b = dly_tag != "" ? dly_tag : "AIR"
    else
      long_b = dly_tag != "" ? dly_tag : "ON TIME"
      short_b = dly_tag != "" ? dly_tag : "ON TM"
    end
    var b = long_b
    if 1 + flt_w + 2 + text_ink_width(b) > w - 1
      b = short_b
    end
    self.badge_str = b
    self.badge_x = max(1 + flt_w + 2, w - text_ink_width(b) - 1)
    var dest = (self.st_kind == 5 && self.div_iata != "") ? self.div_iata : self.arr_iata
    self.arr_x = w - text_ink_width(dest) - 1

    # View 1: Departure & Arrival times
    var dp_w = text_ink_width(self.dep_iata)
    var ar_w = text_ink_width(dest)
    var t1 = self.dep_time != "" ? self.dep_time : "--:--"
    if self.dep_tz != "" && 1 + dp_w + 2 + text_ink_width(t1 + " " + self.dep_tz) <= w - 1
      t1 = t1 + " " + self.dep_tz
    end
    self.v1_r1_txt = t1
    self.v1_r1_x = w - text_ink_width(t1) - 1
    self.v1_r1_c = self.st_kind == 4 ? 0xFF3B30 : (self.dep_act ? 0x00E676 : self.fg)

    var t2 = self.arr_time != "" ? self.arr_time : "--:--"
    if self.arr_tz != "" && 1 + ar_w + 2 + text_ink_width(t2 + " " + self.arr_tz) <= w - 1
      t2 = t2 + " " + self.arr_tz
    end
    self.v1_r2_txt = t2
    self.v1_r2_x = w - text_ink_width(t2) - 1
    self.v1_r2_c = self.st_kind == 4 ? 0xFF3B30 : (self.arr_act ? 0x00E676 : (self.delay_m >= 15 ? self.st_col : self.fg))

    # View 2: Context-aware live details (ETA + telemetry, gates/baggage, or status)
    var r1 = ""
    var r1c = self.fg
    var r2 = ""
    var r2c = 0x9BB0C4
    var dg = self.fmt_gate(self.dep_term, self.dep_gate)
    var ag = self.fmt_gate(self.arr_term, self.arr_gate)

    if self.st_kind == 2
      # Airborne: ETA + live altitude & speed
      if self.rem_min >= 0
        r1 = "ETA " + self.fmt_dur(self.rem_min) + " " + str(self.pct) + "%"
        if text_ink_width(r1) > w - 2
          r1 = "ETA " + self.fmt_dur(self.rem_min)
        end
      elif self.phase != ""
        r1 = self.phase
      else
        r1 = "EN ROUTE"
      end
      r1c = self.st_col

      if self.alt_ft >= 0 && self.spd_mph >= 0
        var alt_s = ""
        var spd_s = ""
        if self.metric
          var alt_m = int(self.alt_ft * 0.3048 + 0.5)
          var spd_k = int(self.spd_mph * 1.60934 + 0.5)
          if alt_m >= 10000
            alt_s = str(round(alt_m / 1000.0)) + "KM"
          elif alt_m >= 1000
            alt_s = str(round(alt_m / 1000.0, 1)) + "KM"
          else
            alt_s = str(alt_m) + "M"
          end
          spd_s = str(spd_k) + "KMH"
        else
          if self.alt_ft >= 10000
            alt_s = str(round(self.alt_ft / 1000.0)) + "KFT"
          elif self.alt_ft >= 1000
            alt_s = str(round(self.alt_ft / 1000.0, 1)) + "KFT"
          else
            alt_s = str(self.alt_ft) + "FT"
          end
          spd_s = str(self.spd_mph) + "MPH"
        end
        r2 = alt_s + " " + spd_s
        r2c = self.accent
      elif ag != ""
        r2 = "ARR " + ag
      elif self.equip != ""
        r2 = self.equip + (self.dur_str != "" ? " " + self.dur_str : "")
      else
        r2 = self.dur_str != "" ? "DUR " + self.dur_str : self.st_word
      end
    elif self.st_kind == 3
      # Landed: arrival gate & baggage claim
      r1 = ag != "" ? "ARR " + ag : (dly_tag != "" ? "LATE " + self.fmt_dur(self.delay_m) : "ON TIME")
      r1c = ag != "" ? self.fg : self.st_col
      if self.arr_bag != ""
        r2 = "BAG " + self.arr_bag
        r2c = 0xFFD54F
      elif self.dur_str != "" && self.equip != ""
        r2 = self.equip + " " + self.dur_str
      elif self.dur_str != ""
        r2 = "DUR " + self.dur_str
      else
        r2 = "ARRIVED"
      end
    elif self.st_kind == 4 || self.st_kind == 5
      # Canceled or Diverted
      r1 = self.st_kind == 4 ? "CANCELED" : (self.div_iata != "" ? "DIV TO " + self.div_iata : "DIVERTED")
      r1c = self.st_col
      r2 = self.st_desc != "" ? self.st_desc : (dg != "" ? "DEP " + dg : self.st_word)
      r2c = self.fg
    else
      # Scheduled: departure gate or countdown + arrival gate / aircraft
      if dg != ""
        r1 = "DEP " + dg
        r1c = self.fg
      elif self.to_dep_min > 0 && self.to_dep_min < 1440
        r1 = "DEP IN " + self.fmt_dur(self.to_dep_min)
        r1c = self.accent
      else
        r1 = self.st_desc != "" ? self.st_desc : "SCHEDULED"
        r1c = self.st_col
      end
      if ag != ""
        r2 = "ARR " + ag
      elif self.to_dep_min > 0 && self.to_dep_min < 1440 && dg != ""
        r2 = "IN " + self.fmt_dur(self.to_dep_min)
        r2c = self.accent
      elif self.equip != ""
        r2 = self.equip + (self.dur_str != "" ? " " + self.dur_str : "")
      else
        r2 = self.dur_str != "" ? "DUR " + self.dur_str : self.st_word
      end
    end

    self.v2_r1_txt = r1
    self.v2_r1_c = r1c
    var r1w = text_ink_width(r1)
    self.v2_r1_sc = r1w > w - 2
    self.v2_r1_x = self.v2_r1_sc ? 1 : max(1, (w - r1w) / 2)

    self.v2_r2_txt = r2
    self.v2_r2_c = r2c
    var r2w = text_ink_width(r2)
    self.v2_r2_sc = r2w > w - 2
    self.v2_r2_x = self.v2_r2_sc ? 1 : max(1, (w - r2w) / 2)

    # 32x8 multi-color ticker segments (built once per update)
    var runs = [
      [self.flt_code + " ", self.accent],
      [self.dep_iata + "-" + dest + " ", self.fg],
      [long_b, self.st_col]
    ]
    if self.dep_time != ""
      runs.push([" DEP " + self.dep_time, 0xA8C0D8])
      if dg != "" runs.push([" " + dg, 0xFFD54F]) end
    end
    if self.arr_time != ""
      runs.push([" ARR " + self.arr_time, 0xA8C0D8])
      if ag != "" runs.push([" " + ag, 0xFFD54F]) end
    end
    if self.st_kind == 2 && self.rem_min >= 0
      runs.push([" ETA " + self.fmt_dur(self.rem_min), self.st_col])
    end
    if self.st_kind == 3 && self.arr_bag != ""
      runs.push([" BAG " + self.arr_bag, 0xFFD54F])
    end
    self.mini_runs = runs
  end

  def loop()
    if self.flt_code == "" return end
    if self.ticks <= 0
      if !self.has_cfg_date && year() < 2020
        return
      end
      self.ticks = self.period
      if !self.in_flight
        self.fetch_probe(0)
      end
    end
    self.ticks -= 1

    # Refresh live progress/ETA countdown once every 30s without an HTTP call
    if self.loaded && (self.st_kind == 1 || self.st_kind == 2)
      self.ui_tick += 1
      if self.ui_tick >= 30
        self.ui_tick = 0
        self.build_ui()
      end
    end
  end

  def on_show()
    self.view = 0
    self.step_ms = now_ms()
  end

  def duration()
    if self.loaded && height() >= 16
      return self.dwell_ms * 3
    end
    return 0
  end

  def on_knob(event)
    if event != "left" && event != "right" && event != "press"
      return false
    end
    if event == "press"
      self.ticks = 0
      return true
    end
    if self.loaded
      self.view = event == "right" ? (self.view + 1) % 3 : (self.view + 2) % 3
      self.step_ms = now_ms()
    end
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

    # Loading or error state
    if !self.loaded
      if h >= 16
        # Hand-drawn 9x9 airplane silhouette at (2, 3)
        line(2, 7, 10, 7, self.accent)
        line(6, 3, 6, 11, self.accent)
        line(5, 4, 5, 10, self.accent)
        line(2, 5, 2, 9, self.accent)
        pixel(3, 6, self.accent)
        pixel(3, 8, self.accent)
        text(14, 6, self.flt_code == "" ? "FLIGHT" : self.flt_code, self.accent)
        if self.err_str != ""
          text(14, 14, self.err_str, 0xFF4433)
        else
          text(14, 14, "LOADING", 0x8899AA)
        end
      else
        # 7x7 mini airplane at (0, 0)
        line(0, 3, 6, 3, self.accent)
        line(3, 0, 3, 6, self.accent)
        pixel(2, 1, self.accent)
        pixel(2, 5, self.accent)
        pixel(0, 2, self.accent)
        pixel(0, 4, self.accent)
        scroll_text(8, 6, w - 8, self.mini_runs, self.fg, self.mini_opts)
      end
      return
    end

    # Compact 32x8 layout
    if h < 16
      var ic = self.st_kind == 2 ? self.accent : self.st_col
      line(0, 3, 6, 3, ic)
      line(3, 0, 3, 6, ic)
      pixel(2, 1, ic)
      pixel(2, 5, ic)
      pixel(0, 2, ic)
      pixel(0, 4, ic)
      scroll_text(8, 6, w - 8, self.mini_runs, self.fg, self.mini_opts)
      return
    end

    # 52x16 multi-view layout: auto-cycle every dwell_ms
    var now = now_ms()
    if now - self.step_ms >= self.dwell_ms
      self.view = (self.view + 1) % 3
      self.step_ms = now
    end

    var dest = (self.st_kind == 5 && self.div_iata != "") ? self.div_iata : self.arr_iata

    if self.view == 0
      # View 0: Flight code + status badge on row 1, route + live airplane track on row 2
      text(1, 6, self.flt_code, self.accent)
      text(self.badge_x, 6, self.badge_str, self.st_col)

      text(1, 14, self.dep_iata, self.fg)
      text(self.arr_x, 14, dest, self.st_kind == 5 ? self.st_col : self.fg)

      # Flight track between origin and destination
      var tx0 = 15
      var tx1 = self.arr_x - 3
      if tx1 - tx0 >= 8
        if self.st_kind == 4
          # Red X for canceled
          var cx = (tx0 + tx1) / 2
          line(cx - 2, 9, cx + 2, 13, 0xFF3B30)
          line(cx - 2, 13, cx + 2, 9, 0xFF3B30)
        else
          # Track baseline
          line(tx0, 11, tx1, 11, 0x263240)
          var px = tx0 + 2
          if self.st_kind == 3
            px = tx1 - 2
            line(tx0, 11, px, 11, self.st_col)
          elif self.st_kind == 2
            var span = (tx1 - 2) - (tx0 + 2)
            px = tx0 + 2 + span * self.pct / 100
            line(tx0, 11, px, 11, self.accent)
          end
          # 5x5 mini airplane pointing right at (px, 11)
          var pc = self.st_kind == 3 ? self.st_col : self.accent
          line(px - 2, 11, px + 2, 11, pc)
          line(px, 9, px, 13, pc)
          pixel(px - 1, 10, pc)
          pixel(px - 1, 12, pc)
          pixel(px - 2, 10, pc)
        end
      end
    elif self.view == 1
      # View 1: Departure & Arrival times
      text(1, 6, self.dep_iata, self.accent)
      text(self.v1_r1_x, 6, self.v1_r1_txt, self.v1_r1_c)
      text(1, 14, dest, self.st_kind == 5 ? self.st_col : 0x66D9EF)
      text(self.v1_r2_x, 14, self.v1_r2_txt, self.v1_r2_c)
    else
      # View 2: Context-aware details (ETA / altitude & speed / gates / baggage)
      if self.v2_r1_sc
        scroll_text(1, 6, w - 2, self.v2_r1_txt, self.v2_r1_c, self.scroll_opts)
      else
        text(self.v2_r1_x, 6, self.v2_r1_txt, self.v2_r1_c)
      end
      if self.v2_r2_sc
        scroll_text(1, 14, w - 2, self.v2_r2_txt, self.v2_r2_c, self.scroll_opts)
      else
        text(self.v2_r2_x, 14, self.v2_r2_txt, self.v2_r2_c)
      end
    end

    # Bottom-row (y = 15) view indicator pips
    var px0 = (w - 8) / 2
    for vi : 0 .. 2
      rect_fill(px0 + vi * 3, 15, 2, 1, vi == self.view ? self.accent : 0x26303C)
    end

    # Subtle stale indicator dot at top-left if 3+ refreshes failed
    if self.fails >= 3
      pixel(0, 0, 0xFF3322)
    end
  end
end

return FlightStatus()
