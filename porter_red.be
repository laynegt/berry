# @name    Porter Red Line
# @desc    Live MBTA Red Line departures from Porter Square and active alerts
# @version 1.1
# @config  stop   text   "Stop ID"         default="place-portr" help="MBTA stop ID (place-portr = Porter Square)"
# @config  dir    select "Direction"       default=both options=both,south,north
# @config  branch bool   "Show A/B"        default=true help="Label Ashmont (A) and Braintree (B) trains"
# @config  walk   number "Min minutes"     default=0 min=0 max=30 unit=min help="Hide trains leaving sooner than this"
# @config  every  number "Refresh"         default=30 min=15 max=300 unit=s
# @config  minsev number "Min alert level" default=1 min=1 max=10 help="Minimum MBTA alert severity (1=all, 3=delays)"
# @config  tint   color  "Line color"      default=#DA291C

import json

class PorterRed
  var url, alert_url, dir, branch, walk, period, minsev, tint, fg
  var sb, nb, sb_runs, nb_runs, sb_runs_off, nb_runs_off, hdr_runs
  var alerts, alerts_loaded, max_sev, no_alert_hdr, no_alert_msg, alert_wait
  var ticks, alert_ticks, cd_ticks, in_flight, alert_in_flight, loaded, page, view
  var opts, alert_opts, scroll_opts

  def init()
    var stop = store.get("stop")
    if stop == nil || stop == "" stop = "place-portr" end
    self.dir = store.get("dir")
    self.branch = store.get("branch")
    self.walk = int(store.get("walk"))
    self.period = int(store.get("every"))
    self.minsev = int(store.get("minsev"))
    self.tint = store.get("tint")
    self.fg = settings.get("textColor")
    if self.fg == nil self.fg = 0xFFFFFF end

    self.url = "https://api-v3.mbta.com/predictions?filter%5Bstop%5D=" + stop +
               "&filter%5Broute%5D=Red&sort=departure_time" +
               "&fields%5Bprediction%5D=departure_time,direction_id,status&page%5Blimit%5D=20"
    if self.dir == "south"
      self.url += "&filter%5Bdirection_id%5D=0"
    elif self.dir == "north"
      self.url += "&filter%5Bdirection_id%5D=1"
    end
    if self.branch && self.dir != "north"
      self.url += "&include=trip&fields%5Btrip%5D=headsign"
    end

    self.alert_url = "https://api-v3.mbta.com/alerts?filter%5Broute%5D=Red" +
                     "&filter%5Bdatetime%5D=NOW&filter%5Blifecycle%5D=NEW,ONGOING" +
                     "&sort=-severity&fields%5Balert%5D=header,short_header,effect,severity" +
                     "&page%5Blimit%5D=10"

    var title = stop == "place-portr" ? "PORTER " : "RED "
    if self.dir == "south"
      self.hdr_runs = [[title, self.fg], ["SB", 0xFF5544]]
    else
      self.hdr_runs = [[title, self.fg], ["NB", 0xFF8855]]
    end

    self.sb = []
    self.nb = []
    self.sb_runs = [["...", 0x666666]]
    self.nb_runs = [["...", 0x666666]]
    self.sb_runs_off = self.sb_runs
    self.nb_runs_off = self.nb_runs
    self.alerts = []
    self.alerts_loaded = false
    self.max_sev = 0
    self.no_alert_hdr = [["RED LINE", self.fg]]
    self.no_alert_msg = [["NO ALERTS", 0x00E676]]
    self.alert_wait = [["LOADING...", 0x666666]]
    self.ticks = 0
    self.alert_ticks = 0
    self.cd_ticks = 0
    self.in_flight = false
    self.alert_in_flight = false
    self.loaded = false
    self.page = 0
    self.view = 0
    self.opts = {"cap": 24576}
    self.alert_opts = {"cap": 8192}
    self.scroll_opts = {"mode": "wrap", "speed": 115, "holdMs": 800, "gap": 12, "repeat": 1}
  end

  def on_body(body, status)
    self.in_flight = false
    if body == nil || status != 200 return end
    var doc = json.load(body)
    if !isinstance(doc, map) return end

    var heads = {}
    var inc = doc.find("included")
    if isinstance(inc, list)
      for item : inc
        if !isinstance(item, map) continue end
        var tid = item.find("id")
        var attr = item.find("attributes")
        if tid != nil && isinstance(attr, map)
          var hs = attr.find("headsign")
          if hs == "Ashmont" heads[tid] = "A"
          elif hs == "Braintree" heads[tid] = "B" end
        end
      end
    end

    var data = doc.find("data")
    if !isinstance(data, list) return end

    var sb = []
    var nb = []
    for p : data
      if !isinstance(p, map) continue end
      var attr = p.find("attributes")
      if !isinstance(attr, map) continue end
      var dep = attr.find("departure_time")
      if dep == nil continue end
      var dir_id = attr.find("direction_id")
      if dir_id != 0 && dir_id != 1 continue end

      var m = re.search("(\\d+)-(\\d+)-(\\d+)T(\\d+):(\\d+):(\\d+)(.*)", dep)
      if m == nil continue end
      var y = int(num(m[1], 0))
      var mo = int(num(m[2], 0))
      var dy = int(num(m[3], 0))
      var hh = int(num(m[4], 0))
      var mm = int(num(m[5], 0))
      var ss = int(num(m[6], 0))
      if y < 2000 continue end
      if mo <= 2
        y -= 1
        mo += 12
      end
      var days = 365 * y + y / 4 - y / 100 + y / 400 + (153 * mo - 457) / 5 + dy - 719469
      var tz = 0
      var tm = re.search("([+-])(\\d+):(\\d+)", m[7])
      if tm != nil
        tz = (int(num(tm[2], 0)) * 60 + int(num(tm[3], 0))) * 60
        if tm[1] == "-" tz = -tz end
      end
      var utc = days * 86400 + hh * 3600 + mm * 60 + ss - tz

      var st = attr.find("status")
      var brd = (st == "Boarding")
      var tag = ""
      if dir_id == 0 && self.branch
        var rel = p.find("relationships")
        if isinstance(rel, map)
          var tr = rel.find("trip")
          if isinstance(tr, map)
            var td = tr.find("data")
            if isinstance(td, map)
              var tid = td.find("id")
              if tid != nil tag = heads.find(tid, "") end
            end
          end
        end
      end

      if dir_id == 0
        if size(sb) < 6 sb.push([utc, tag, brd]) end
      else
        if size(nb) < 6 nb.push([utc, "", brd]) end
      end
    end

    self.sb = sb
    self.nb = nb
    self.loaded = true
    self.rebuild()
  end

  def on_alerts(body, status)
    self.alert_in_flight = false
    if body == nil || status != 200 return end
    var doc = json.load(body)
    if !isinstance(doc, map) return end
    var data = doc.find("data")
    if !isinstance(data, list) return end

    var raw = []
    var top_sev = 0
    for item : data
      if size(raw) >= 8 break end
      if !isinstance(item, map) continue end
      var attr = item.find("attributes")
      if !isinstance(attr, map) continue end
      var sev = int(num(attr.find("severity"), 1))
      if sev < self.minsev continue end
      var sh = attr.find("short_header")
      var hdr = attr.find("header")
      var msg = (sh != nil && sh != "") ? sh : hdr
      if msg == nil || msg == "" continue end

      var eff = attr.find("effect")
      var lbl = "ALERT"
      if eff == "DELAY" lbl = "DELAY"
      elif eff == "SHUTTLE" lbl = "BUS"
      elif eff == "SUSPENSION" lbl = "SUSP"
      elif eff == "SERVICE_CHANGE" lbl = "CHANGE"
      elif eff == "STATION_CLOSURE" || eff == "STOP_CLOSURE" lbl = "CLOSED"
      elif eff == "STATION_ISSUE" lbl = "ISSUE"
      elif eff == "DETOUR" lbl = "DETOUR"
      elif eff == "TRACK_CHANGE" lbl = "TRACK"
      elif eff == "NOTICE" lbl = "NOTICE"
      elif eff == "ELEVATOR_CLOSURE" lbl = "ELEV"
      elif eff == "ESCALATOR_CLOSURE" lbl = "ESCAL" end

      var col = 0x44AAFF
      if sev >= 6 col = 0xFF3322
      elif sev >= 3 col = 0xFFAA00 end
      if sev > top_sev top_sev = sev end
      raw.push([lbl, msg, col, sev])
    end

    var n = size(raw)
    var built = []
    for i : 0 .. n - 1
      var r = raw[i]
      var hdr_runs = n > 1 ? [[r[0], r[2]], [" " + str(i + 1) + "/" + str(n), 0x888888]] : [[r[0], r[2]]]
      built.push([hdr_runs, r[1], r[2], r[3]])
    end

    self.alerts = built
    self.max_sev = top_sev
    self.alerts_loaded = true
    var total = n > 0 ? n + 1 : 2
    if self.view >= total self.view = 0 end
  end

  def rebuild()
    var now_ms_val = epoch_ms()
    if !self.loaded || now_ms_val < 0
      self.sb_runs = [["...", 0x666666]]
      self.nb_runs = [["...", 0x666666]]
      self.sb_runs_off = self.sb_runs
      self.nb_runs_off = self.nb_runs
      return
    end
    var now_s = int(now_ms_val / 1000)
    var single_tall = (height() >= 16 && self.dir != "both")
    var max_w = single_tall ? width() - 16 : (height() < 16 ? width() - 14 : width() - 24)
    var max_n = single_tall ? 4 : 3

    for side : 0 .. 1
      var entries = side == 0 ? self.sb : self.nb
      var has_tags = (side == 0 && self.branch)
      var runs = []
      var runs_off = []
      var shown = 0
      var last_num = false
      var has_arr = false

      for e : entries
        if shown >= max_n break end
        var diff = e[0] - now_s
        if diff < -30 continue end
        var mins = diff < 30 ? 0 : int((diff + 30) / 60)
        if mins < self.walk || mins > 99 continue end

        var is_brd = e[2] || mins == 0
        var txt = is_brd ? "ARR" : str(mins)
        var col = self.fg
        if is_brd
          col = 0x00E676
        elif mins <= 2
          col = 0xFFAA00
        end

        var tag = has_tags ? e[1] : ""
        var piece = []
        var piece_off = []
        if shown > 0
          var sep = [has_tags ? "①" : ",", 0x777777]
          piece.push(sep)
          piece_off.push(sep)
        end
        piece.push([txt, col])
        piece_off.push([txt, is_brd ? 0x000000 : col])
        if tag != ""
          var trun = [tag, tag == "A" ? 0xFF6688 : 0x66CCFF]
          piece.push(trun)
          piece_off.push(trun)
        end

        var test = []
        for r : runs test.push(r) end
        for r : piece test.push(r) end
        if !has_tags && !is_brd
          test.push(["m", 0x777777])
        end
        if shown > 0 && text_ink_width(test) > max_w
          break
        end
        for r : piece runs.push(r) end
        for r : piece_off runs_off.push(r) end
        if is_brd has_arr = true end
        last_num = !is_brd
        shown += 1
      end

      if shown == 0
        runs = [["--", 0x666666]]
        has_arr = false
      elif !has_tags && last_num
        var mrun = ["m", 0x777777]
        runs.push(mrun)
        runs_off.push(mrun)
      end

      if side == 0
        self.sb_runs = runs
        self.sb_runs_off = has_arr ? runs_off : runs
      else
        self.nb_runs = runs
        self.nb_runs_off = has_arr ? runs_off : runs
      end
    end
  end

  def loop()
    if self.ticks <= 0
      self.ticks = self.period
      if !self.in_flight
        self.in_flight = true
        http.get(self.url, / b, st -> self.on_body(b, st), self.opts)
      end
    end
    self.ticks -= 1

    if self.alert_ticks <= 0
      self.alert_ticks = max(self.period, 60)
      if !self.alert_in_flight
        self.alert_in_flight = true
        http.get(self.alert_url, / b, st -> self.on_alerts(b, st), self.alert_opts)
      end
    end
    self.alert_ticks -= 1

    if self.loaded
      if self.cd_ticks <= 0
        self.cd_ticks = 10
        self.rebuild()
      end
      self.cd_ticks -= 1
    end
  end

  def draw()
    clear()
    var h = height()
    if self.view > 0
      var n = size(self.alerts)
      if h >= 16
        if !self.alerts_loaded
          rect_fill(5, 2, 4, 12, self.tint)
          rect_fill(3, 3, 8, 10, self.tint)
          rect_fill(2, 4, 10, 8, self.tint)
          rect_fill(1, 6, 12, 4, self.tint)
          rect_fill(5, 3, 4, 10, 0xDCDCDC)
          rect_fill(3, 4, 8, 8, 0xDCDCDC)
          rect_fill(2, 6, 10, 4, 0xDCDCDC)
          rect_fill(4, 5, 6, 2, 0x000000)
          rect_fill(6, 7, 2, 5, 0x000000)
          text(15, 6, self.no_alert_hdr)
          text(15, 14, self.alert_wait)
        elif n == 0
          rect_fill(5, 2, 4, 12, 0x00C853)
          rect_fill(3, 3, 8, 10, 0x00C853)
          rect_fill(2, 4, 10, 8, 0x00C853)
          rect_fill(1, 6, 12, 4, 0x00C853)
          line(4, 8, 6, 10, 0xFFFFFF)
          line(6, 10, 10, 6, 0xFFFFFF)
          text(15, 6, self.no_alert_hdr)
          text(15, 14, self.no_alert_msg)
        else
          var idx = self.view - 1
          if idx >= n idx = 0 end
          var al = self.alerts[idx]
          var acol = al[2]
          pixel(6, 2, acol)
          rect_fill(5, 3, 3, 2, acol)
          rect_fill(4, 5, 5, 2, acol)
          rect_fill(3, 7, 7, 2, acol)
          rect_fill(2, 9, 9, 2, acol)
          rect_fill(1, 11, 11, 2, acol)
          rect_fill(6, 5, 1, 4, 0x000000)
          pixel(6, 10, 0x000000)
          text(15, 6, al[0])
          scroll_text(15, 14, width() - 15, al[1], self.fg, self.scroll_opts)
        end
      else
        if !self.alerts_loaded
          text(2, 6, self.alert_wait)
        elif n == 0
          text(2, 6, self.no_alert_msg)
        else
          var idx = self.view - 1
          if idx >= n idx = 0 end
          var al = self.alerts[idx]
          var acol = al[2]
          pixel(3, 1, acol)
          rect_fill(2, 2, 3, 2, acol)
          rect_fill(1, 4, 5, 2, acol)
          rect_fill(0, 6, 7, 1, acol)
          rect_fill(3, 3, 1, 2, 0x000000)
          pixel(3, 6, 0x000000)
          scroll_text(9, 6, width() - 9, al[1], self.fg, self.scroll_opts)
        end
      end
      return
    end

    var arr_on = (now_ms() % 1000) < 650
    var sb_r = arr_on ? self.sb_runs : self.sb_runs_off
    var nb_r = arr_on ? self.nb_runs : self.nb_runs_off

    if h >= 16
      # 12x12 MBTA Red Line T roundel: red ring, white disc, bold black T
      rect_fill(5, 2, 4, 12, self.tint)
      rect_fill(3, 3, 8, 10, self.tint)
      rect_fill(2, 4, 10, 8, self.tint)
      rect_fill(1, 6, 12, 4, self.tint)
      rect_fill(5, 3, 4, 10, 0xDCDCDC)
      rect_fill(3, 4, 8, 8, 0xDCDCDC)
      rect_fill(2, 6, 10, 4, 0xDCDCDC)
      rect_fill(4, 5, 6, 2, 0x000000)
      rect_fill(6, 7, 2, 5, 0x000000)

      if self.max_sev >= 3
        rect_fill(width() - 2, 0, 2, 1, self.max_sev >= 6 ? 0xFF3322 : 0xFFAA00)
      end

      if self.dir == "both"
        text(15, 6, "S", 0xFF5544)
        text(21, 6, sb_r)
        text(15, 14, "N", 0xFF8855)
        text(21, 14, nb_r)
      elif self.dir == "south"
        text(16, 6, self.hdr_runs)
        text(16, 14, sb_r)
      else
        text(16, 6, self.hdr_runs)
        text(16, 14, nb_r)
      end
    else
      # 8x8 mini MBTA T roundel
      rect_fill(2, 0, 4, 8, self.tint)
      rect_fill(1, 1, 6, 6, self.tint)
      rect_fill(0, 2, 8, 4, self.tint)
      rect_fill(2, 1, 4, 6, 0xDCDCDC)
      rect_fill(1, 2, 6, 4, 0xDCDCDC)
      rect_fill(2, 2, 4, 1, 0x000000)
      rect_fill(3, 3, 2, 4, 0x000000)

      var show_sb = (self.dir == "south") || (self.dir == "both" && self.page == 0)
      if show_sb
        text(9, 6, "S", 0xFF5544)
        text(14, 6, sb_r)
      else
        text(9, 6, "N", 0xFF8855)
        text(14, 6, nb_r)
      end
    end
  end

  def on_knob(event)
    if event != "left" && event != "right" return false end
    var total = size(self.alerts) > 0 ? size(self.alerts) + 1 : 2
    if event == "right"
      self.view = (self.view + 1) % total
    else
      self.view = (self.view + total - 1) % total
    end
    return true
  end

  def on_hide()
    self.view = 0
    if height() < 16 && self.dir == "both"
      self.page = 1 - self.page
    end
  end

  def on_button(btn)
    if btn == "select"
      self.ticks = 0
      self.alert_ticks = 0
      return true
    end
  end
end

return PorterRed()
