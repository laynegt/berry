# @name    CPU Dash
# @desc    Live CPU cores, overall usage, temps and fan speed from Libre Hardware Monitor
# @version 1.0
# @config  host    text   "LHM server"  default="http://192.168.50.205:8085" help="Libre Hardware Monitor web server URL"
# @config  every   number "Refresh"     default=2 min=1 max=60 unit=s help="Polling interval in seconds"
# @config  fan     text   "Fan sensor"  default="CPU_Fan" help="CPU fan sensor name in LHM"
# @config  cores   select "Core view"   default=threads options=threads,physical help="Show all logical threads or paired physical cores"
# @config  unit    select "Temp unit"   default=C options=C,F
# @config  warn_t  number "Warm temp"   default=70 min=40 max=95 unit=C group="Thresholds"
# @config  hot_t   number "Hot temp"    default=85 min=50 max=105 unit=C group="Thresholds"
# @config  max_rpm number "Max fan RPM" default=2000 min=500 max=6000 unit=RPM group="Thresholds"
# @config  fan_c   color  "Fan color"   default=#38BDF8 group="Colors"

import string

class CpuDash
  var url, period, fan_name, core_mode, unit, warn_t, hot_t, max_rpm, fan_c, fg
  var http_opts, bar_cols
  var ticks, in_flight, loaded, fails, view
  var total_pct, peak_pct, t_die, t_c1, t_c2, fan_rpm, fan_pct, pkg_w
  var has_ccds, bar_h, bar_n
  var pct_str, pct_col, pct_x, pct_w_px
  var t1_str, t1_col, t1_x, t2_str, t2_col, t2_x
  var tdie_str, tdie_col, tdie_x, tdie_bar
  var fan_str, fan_x, fan_bar_px, fan_step_ms
  var fan_rpm_str, fan_pct_str, pwr_str, pwr_x
  var peak_str, peak_x, cpu_hdr_runs, tdie_runs, ccd_runs
  var mini_runs

  def init()
    var h = store.get("host")
    if h == nil || h == "" h = "http://192.168.50.205:8085" end
    var hm = re.search("^(https?://[^/]+)", h)
    self.url = hm != nil ? hm[1] + "/data.json" : "http://" + h + "/data.json"

    self.period = max(1, int(store.get("every")))
    self.fan_name = store.get("fan")
    if self.fan_name == nil || self.fan_name == "" self.fan_name = "CPU_Fan" end
    self.core_mode = store.get("cores")
    self.unit = store.get("unit")
    self.warn_t = int(store.get("warn_t"))
    self.hot_t = int(store.get("hot_t"))
    self.max_rpm = max(500, int(store.get("max_rpm")))
    self.fan_c = store.get("fan_c")
    self.fg = settings.get("textColor")
    if self.fg == nil self.fg = 0xFFFFFF end

    self.http_opts = {"cap": 65536}
    self.bar_cols = [
      0x00A878, 0x00CC66, 0x22DD44, 0x66EE22, 0xBBEE00,
      0xFFD000, 0xFF9900, 0xFF6000, 0xFF3311, 0xFF1122
    ]

    self.ticks = 0
    self.in_flight = false
    self.loaded = false
    self.fails = 0
    self.view = 0

    self.total_pct = 0
    self.peak_pct = 0
    self.t_die = nil
    self.t_c1 = nil
    self.t_c2 = nil
    self.fan_rpm = 0
    self.fan_pct = nil
    self.pkg_w = nil
    self.has_ccds = false
    self.bar_h = []
    self.bar_n = 0

    self.pct_str = "--%"
    self.pct_col = 0x666666
    self.pct_x = 36
    self.pct_w_px = 0
    self.t1_str = "--°"
    self.t1_col = 0x666666
    self.t1_x = 2
    self.t2_str = "--°"
    self.t2_col = 0x666666
    self.t2_x = 19
    self.tdie_str = "--°"
    self.tdie_col = 0x666666
    self.tdie_x = 10
    self.tdie_bar = 0
    self.fan_str = "--"
    self.fan_x = 40
    self.fan_bar_px = 0
    self.fan_step_ms = 0
    self.fan_rpm_str = "-- RPM"
    self.fan_pct_str = "PWM --"
    self.pwr_str = ""
    self.pwr_x = 40
    self.peak_str = "PK --%"
    self.peak_x = 24
    self.cpu_hdr_runs = [["CPU ", 0x8899AA], ["--%", 0x666666]]
    self.tdie_runs = [["DIE ", 0x8899AA], ["--°", 0x666666]]
    self.ccd_runs = [["C1 ", 0x8899AA], ["--°", 0x666666]]
    self.mini_runs = [["CPU ", 0x8899AA], ["...", 0x666666]]
  end

  def setup()
    self.loop()
  end

  def fmt_t(tc)
    if tc == nil return "--°" end
    var v = self.unit == "F" ? round(tc * 9.0 / 5.0 + 32.0) : round(tc)
    return str(v) + "°"
  end

  def col_t(tc)
    if tc == nil return 0x666666 end
    if tc >= self.hot_t return 0xFF3322 end
    if tc >= self.warn_t return 0xFFAA00 end
    if tc >= 50 return 0x00E676 end
    return 0x38BDF8
  end

  def col_pct(p)
    if p >= 90 return 0xFF3322 end
    if p >= 75 return 0xFF8800 end
    if p >= 50 return 0xFFD000 end
    return 0x00E676
  end

  def find_val(body, key, sfx)
    var needle = "\"Text\":\"" + key + "\""
    var pos = 0
    var nlen = size(body)
    while pos < nlen
      var i = string.find(body, needle, pos)
      if i < 0 return nil end
      var close = string.find(body, "}", i)
      if close < 0 close = min(nlen, i + 260) end
      var vi = string.find(body, "\"Value\":\"", i)
      if vi >= 0 && vi < close
        var vs = vi + 9
        var ve = string.find(body, "\"", vs)
        if ve > vs && ve < close
          var raw = body[vs .. ve - 1]
          if sfx == "" || string.find(raw, sfx) >= 0
            var sp = string.find(raw, " ")
            var ns = sp > 0 ? raw[0 .. sp - 1] : raw
            var v = num(ns)
            if v != nil return v end
          end
        end
      end
      pos = close + 1
    end
    return nil
  end

  def on_body(body, status)
    self.in_flight = false
    if body == nil || status != 200
      self.fails += 1
      return
    end

    # Overall CPU Total %
    var tot = self.find_val(body, "CPU Total", "%")
    if tot == nil
      self.fails += 1
      return
    end
    self.total_pct = clamp(round(tot), 0, 100)

    # Temperatures (Tctl/Tdie, CCD1, CCD2, with Intel/motherboard fallbacks)
    var td = self.find_val(body, "Core (Tctl/Tdie)", "")
    if td == nil td = self.find_val(body, "CPU Package", "") end
    if td == nil td = self.find_val(body, "CPU Core", "") end
    self.t_die = td

    var c1 = self.find_val(body, "CCD1 (Tdie)", "")
    var c2 = self.find_val(body, "CCD2 (Tdie)", "")
    self.t_c1 = c1
    self.t_c2 = c2
    self.has_ccds = (c1 != nil && c2 != nil)

    # CPU Fan RPM and duty %
    var rpm = self.find_val(body, self.fan_name, "RPM")
    if rpm != nil self.fan_rpm = max(0, round(rpm)) end
    var fp = self.find_val(body, self.fan_name + "_Pct", "%")
    if fp == nil fp = self.find_val(body, self.fan_name, "%") end
    self.fan_pct = fp != nil ? clamp(round(fp), 0, 100) : nil

    # CPU Package Power (optional detail)
    var pw = self.find_val(body, "Package", "W")
    self.pkg_w = pw != nil ? round(pw) : nil

    # Per-core activity loads ("CPU Core #1", "CPU Core #2", ...)
    var raw = []
    var pk = 0
    var pos = 0
    var nlen = size(body)
    while pos < nlen && size(raw) < 64
      var i = string.find(body, "\"Text\":\"CPU Core #", pos)
      if i < 0 break end
      var close = string.find(body, "}", i)
      if close < 0 close = min(nlen, i + 260) end
      var vi = string.find(body, "\"Value\":\"", i)
      if vi >= 0 && vi < close
        var vs = vi + 9
        var ve = string.find(body, "\"", vs)
        if ve > vs && ve < close
          var seg = body[vs .. ve - 1]
          if string.find(seg, "%") >= 0
            var sp = string.find(seg, " ")
            var v = num(sp > 0 ? seg[0 .. sp - 1] : seg)
            if v != nil
              raw.push(v)
              var iv = round(v)
              if iv > pk pk = iv end
            end
          end
        end
      end
      pos = close + 1
    end
    self.peak_pct = clamp(pk, 0, 100)

    var vals = raw
    if self.core_mode == "physical" && size(raw) >= 2 && (size(raw) % 2) == 0
      vals = []
      var i = 0
      while i < size(raw)
        vals.push((raw[i] + raw[i + 1]) / 2.0)
        i += 2
      end
    end

    var bh = []
    var limit = min(size(vals), 32)
    var j = 0
    while j < limit
      var v = vals[j]
      var h = v <= 0.5 ? 0 : clamp(int((v + 9.5) / 10.0), 1, 10)
      bh.push(h)
      j += 1
    end
    self.bar_h = bh
    self.bar_n = size(bh)

    self.fails = 0
    self.loaded = true
    self.rebuild()
  end

  def rebuild()
    var w = width()

    # Overall CPU % (right panel x = 35..51, 17px wide)
    self.pct_str = str(self.total_pct) + "%"
    self.pct_col = self.col_pct(self.total_pct)
    var pw = text_ink_width(self.pct_str)
    self.pct_x = w - pw
    self.pct_w_px = int((self.total_pct * 17 + 50) / 100)

    # Temps
    self.tdie_str = self.fmt_t(self.t_die)
    self.tdie_col = self.col_t(self.t_die)
    self.tdie_x = (33 - text_ink_width(self.tdie_str)) / 2
    if self.t_die != nil
      self.tdie_bar = clamp(int(((self.t_die - 25.0) * 8.0) / 70.0), 1, 8)
    else
      self.tdie_bar = 0
    end

    if self.has_ccds
      self.t1_str = self.fmt_t(self.t_c1)
      self.t1_col = self.col_t(self.t_c1)
      self.t1_x = max(0, (16 - text_ink_width(self.t1_str)) / 2)
      self.t2_str = self.fmt_t(self.t_c2)
      self.t2_col = self.col_t(self.t_c2)
      self.t2_x = 17 + max(0, (16 - text_ink_width(self.t2_str)) / 2)
    end

    # Fan speed (compact for View 0, full for View 2)
    if self.fan_rpm >= 1000
      var tenths = round(self.fan_rpm / 100.0)
      self.fan_str = str(tenths / 10) + "." + str(tenths % 10) + "k"
    else
      self.fan_str = str(self.fan_rpm)
    end
    self.fan_x = w - text_ink_width(self.fan_str)
    var ffrac = self.fan_pct != nil ? self.fan_pct : clamp(int((self.fan_rpm * 100) / self.max_rpm), 0, 100)
    self.fan_bar_px = int((ffrac * 17 + 50) / 100)
    if self.fan_rpm <= 0
      self.fan_step_ms = 0
    else
      self.fan_step_ms = clamp(int(180000 / self.fan_rpm), 60, 400)
    end

    self.fan_rpm_str = str(self.fan_rpm) + " RPM"
    self.fan_pct_str = self.fan_pct != nil ? "PWM " + str(self.fan_pct) + "%" : "CPU FAN"

    # Detail views pre-built text runs
    self.tdie_runs = [["DIE ", 0x8899AA], [self.tdie_str, self.tdie_col]]
    if self.pkg_w != nil
      self.pwr_str = str(self.pkg_w) + "W"
      self.pwr_x = w - text_ink_width(self.pwr_str)
    else
      self.pwr_str = ""
    end

    if self.has_ccds
      self.ccd_runs = [
        ["C1 ", 0x8899AA], [self.t1_str, self.t1_col],
        [" C2 ", 0x8899AA], [self.t2_str, self.t2_col]
      ]
    else
      self.ccd_runs = [["CPU ", 0x8899AA], [self.pct_str, self.pct_col]]
    end

    self.cpu_hdr_runs = [["CPU ", 0x8899AA], [self.pct_str, self.pct_col]]
    self.peak_str = "PK " + str(self.peak_pct) + "%"
    self.peak_x = w - text_ink_width(self.peak_str)
    self.mini_runs = [[self.pct_str, self.pct_col], [" ", 0x000000], [self.tdie_str, self.tdie_col]]
  end

  def loop()
    if self.ticks <= 0
      self.ticks = self.period
      if !self.in_flight
        self.in_flight = true
        if http.get(self.url, / b, st -> self.on_body(b, st), self.http_opts) == nil
          self.in_flight = false
        end
      end
    end
    self.ticks -= 1
  end

  def draw_bars(x0, avail_w, y_bot, max_h, split_ccd, pair_gap)
    var n = self.bar_n
    if n <= 0 return end
    if pair_gap && n == 32 && avail_w >= 48
      var start_x = x0 + (avail_w - 48) / 2
      var i = 0
      while i < 32
        var pair = i / 2
        var bx = start_x + pair * 3 + (i % 2) + (pair >= 8 ? 1 : 0)
        var bh = self.bar_h[i]
        if bh == 0
          pixel(bx, y_bot, 0x102028)
        else
          var r = 0
          while r < bh && r < max_h
            var ci = (r * 9) / max(1, max_h - 1)
            pixel(bx, y_bot - r, self.bar_cols[ci])
            r += 1
          end
        end
        i += 1
      end
      return
    end
    var gap = (split_ccd && n >= 16 && (n % 2) == 0) ? 1 : 0
    var bw = max(1, (avail_w - gap) / n)
    var total_w = n * bw + gap
    var start_x = x0 + (avail_w - total_w) / 2
    var half = n / 2
    var i = 0
    while i < n
      var bx = start_x + i * bw + ((gap > 0 && i >= half) ? gap : 0)
      var bh = self.bar_h[i]
      if bh == 0
        rect_fill(bx, y_bot, bw, 1, 0x102028)
      else
        var r = 0
        while r < bh && r < max_h
          var ci = (r * 9) / max(1, max_h - 1)
          rect_fill(bx, y_bot - r, bw, 1, self.bar_cols[ci])
          r += 1
        end
      end
      i += 1
    end
  end

  def draw()
    clear()
    var w = width()
    var h = height()

    if !self.loaded
      var msg = self.fails >= 3 ? "CPU OFF" : "CPU ..."
      var col = self.fails >= 3 ? 0xFF5544 : 0x667788
      text((w - text_ink_width(msg)) / 2, h >= 16 ? 10 : 6, msg, col)
      return
    end

    # Fallback for 32x8 panels
    if h < 16
      text((w - text_ink_width(self.mini_runs)) / 2, 6, self.mini_runs)
      progress(self.total_pct, self.pct_col, 0x161B22)
      return
    end

    # View 1: Temps & Power detail
    if self.view == 1
      # Hand-drawn thermometer (x = 1..6, y = 1..14)
      rect_fill(2, 1, 3, 9, 0x334455)
      rect_fill(3, 2, 1, 8, 0x0D1117)
      rect_fill(1, 10, 5, 4, 0x334455)
      rect_fill(2, 10, 3, 4, self.tdie_col)
      if self.tdie_bar > 0
        rect_fill(3, 10 - self.tdie_bar, 1, self.tdie_bar, self.tdie_col)
      end
      text(8, 6, self.tdie_runs)
      if self.pwr_str != ""
        text(self.pwr_x, 6, self.pwr_str, 0xFFB84D)
      end
      text(8, 14, self.ccd_runs)
      return
    end

    # View 2: Fan & Cooling detail
    if self.view == 2
      # Animated 11x11 fan (center at 6, 7)
      circle(6, 7, 5, 0x263240)
      var f = self.fan_step_ms > 0 ? int((now_ms() / self.fan_step_ms) % 4) : 0
      var fc = self.fan_rpm > 0 ? self.fan_c : 0x445566
      if f == 0
        line(6, 3, 6, 11, fc)
        line(2, 7, 10, 7, fc)
        pixel(7, 4, fc)
        pixel(5, 10, fc)
        pixel(9, 8, fc)
        pixel(3, 6, fc)
      elif f == 1
        line(3, 4, 9, 10, fc)
        line(3, 10, 9, 4, fc)
        pixel(6, 3, fc)
        pixel(6, 11, fc)
      elif f == 2
        line(5, 3, 7, 11, fc)
        line(2, 8, 10, 6, fc)
        pixel(4, 4, fc)
        pixel(8, 10, fc)
      else
        line(7, 3, 5, 11, fc)
        line(2, 6, 10, 8, fc)
        pixel(8, 4, fc)
        pixel(4, 10, fc)
      end
      pixel(6, 7, 0xDDEEFF)

      text(15, 6, self.fan_rpm_str, self.fan_c)
      text(15, 13, self.fan_pct_str, 0x99AABB)
      var bw = w - 16
      rect_fill(15, 15, bw, 1, 0x161B22)
      var fill = int((self.fan_bar_px * bw) / 17)
      if fill > 0
        rect_fill(15, 15, fill, 1, self.fan_c)
      end
      return
    end

    # View 3: Full-width per-core graph
    if self.view == 3
      text(0, 5, self.cpu_hdr_runs)
      text(self.peak_x, 5, self.peak_str, self.col_pct(self.peak_pct))
      self.draw_bars(0, w, 15, 10, true, true)
      return
    end

    # View 0: Main Dashboard (52x16)
    # Left (x = 0..32): CCD1 & CCD2 temps above 32 live core bars
    if self.has_ccds
      text(self.t1_x, 5, self.t1_str, self.t1_col)
      pixel(16, 2, 0x222C38)
      text(self.t2_x, 5, self.t2_str, self.t2_col)
    else
      text(self.tdie_x, 5, self.tdie_str, self.tdie_col)
    end
    self.draw_bars(0, 33, 15, 10, true, false)

    # Subtle vertical divider (x = 33)
    line(33, 0, 33, 15, 0x161B22)

    # Top-Right (x = 35..51, y = 0..7): Tiny CPU chip icon + Overall CPU % + bar
    if self.pct_x >= 39
      rect_fill(35, 1, 3, 3, 0x334455)
      pixel(36, 2, self.pct_col)
      pixel(36, 0, 0x22303C)
      pixel(36, 4, 0x22303C)
    end
    text(self.pct_x, 5, self.pct_str, self.pct_col)
    rect_fill(35, 6, 17, 1, 0x161B22)
    if self.pct_w_px > 0
      rect_fill(35, 6, self.pct_w_px, 1, self.pct_col)
    end

    # Bottom-Right (x = 35..51, y = 9..15): Spinning 3x3 fan icon + RPM + bar
    var spin = self.fan_step_ms > 0 ? int((now_ms() / self.fan_step_ms) % 2) : 0
    var ic = self.fan_rpm > 0 ? self.fan_c : 0x445566
    var fx = 35
    var fy = 10
    if spin == 0
      pixel(fx + 1, fy, ic)
      pixel(fx, fy + 1, ic)
      pixel(fx + 1, fy + 1, 0xDDEEFF)
      pixel(fx + 2, fy + 1, ic)
      pixel(fx + 1, fy + 2, ic)
    else
      pixel(fx, fy, ic)
      pixel(fx + 2, fy, ic)
      pixel(fx + 1, fy + 1, 0xDDEEFF)
      pixel(fx, fy + 2, ic)
      pixel(fx + 2, fy + 2, ic)
    end
    text(self.fan_x, 14, self.fan_str, self.fan_c)
    rect_fill(35, 15, 17, 1, 0x161B22)
    if self.fan_bar_px > 0
      rect_fill(35, 15, self.fan_bar_px, 1, self.fan_c)
    end

    # Tiny stale dot in top-right corner if 3+ consecutive fetches failed
    if self.fails >= 3
      pixel(w - 1, 0, 0xFF3322)
    end
  end

  def on_knob(event)
    if event == "right"
      self.view = (self.view + 1) % 4
      return true
    elif event == "left"
      self.view = (self.view + 3) % 4
      return true
    elif event == "press"
      self.ticks = 0
      return true
    end
    return false
  end

  def on_button(btn)
    if btn == "select"
      self.ticks = 0
      return true
    end
  end

  def on_hide()
    self.view = 0
  end
end

return CpuDash()
