# @name    Jeopardy!
# @desc    Random Jeopardy! clues from the last 20 years of J! Archive
# @author  Antigravity
# @version 1.2
# @config  card_s   number "Card duration"  default=5 min=2 max=15 unit=s help="Seconds to show value, date & category before the clue"
# @config  dwell    number "Clue duration"  default=15 min=5 max=60 unit=s help="Seconds to show each clue before the next"
# @config  per_turn number "Clues per turn" default=2 min=1 max=20 help="How many clues to show each rotation turn"
# @config  years    number "Archive years"  default=20 min=1 max=42 unit=yr help="Pick random games from the last N years"
# @config  speed    slider "Scroll speed"   default=135 min=60 max=250 unit=% help="Category scroll speed (100% = 21 px/s)"
# @config  bg_c     color  "Board blue"     default=#050D38 group="Colors"
# @config  val_c    color  "Dollar color"   default=#FFD000 group="Colors"
# @config  cat_c    color  "Category color" default=#9CD2FF group="Colors"
# @config  date_c   color  "Date color"     default=#C4B5FD group="Colors"
# @config  clue_c   color  "Clue color"     default=#FFFFFF group="Colors"
# @config  tick_c   color  "Tick color"     default=#6E6028 group="Colors"

import string
import math

class Jeopardy
  var card_s, card_ms, dwell_s, dwell_ms, per_turn, years, speed
  var bg_c, bg_hdr, div_c, sep_c, val_c, cat_c, date_c, clue_c, tick_c, tick_off_c, warn_c
  var tr, tg, tb, or_, og, ob, wr, wg, wb
  var tick_n, tick_w, tick_step, tick_x0
  var cat_opts, clue_opts, list_opts, page_opts
  var months, rng, rng_seeded
  var seasons, total_weight, seasons_age
  var pool, has_clue, need_next, visible
  var phase, phase_ms
  var cur_date, cur_val, cur_cat, cur_clue
  var pages, page_ends
  var card_small_runs, val_x, date_x
  var prev_cat_w, prev_clue_w
  var in_flight, fetch_cd, fails, err_msg
  var pend_yr, pend_mo

  def init()
    self.card_s = max(2, int(store.get("card_s")))
    self.card_ms = self.card_s * 1000
    self.dwell_s = max(5, int(store.get("dwell")))
    self.dwell_ms = self.dwell_s * 1000
    self.per_turn = max(1, int(store.get("per_turn")))
    self.years = max(1, int(store.get("years")))
    self.speed = clamp(int(store.get("speed")), 60, 250)

    self.bg_c = store.get("bg_c")
    self.val_c = store.get("val_c")
    self.cat_c = store.get("cat_c")
    self.date_c = store.get("date_c")
    self.clue_c = store.get("clue_c")
    self.tick_c = store.get("tick_c")

    # Derive subtle header shade, board seam, separator, and tick colors
    var br = (self.bg_c >> 16) & 0xFF
    var bg = (self.bg_c >> 8) & 0xFF
    var bb = self.bg_c & 0xFF
    self.bg_hdr = rgb(min(255, br + 5), min(255, bg + 10), min(255, bb + 26))
    self.div_c = rgb(min(255, br + 16), min(255, bg + 28), min(255, bb + 64))
    self.sep_c = rgb(min(255, br + 65), min(255, bg + 85), min(255, bb + 130))

    self.tr = (self.tick_c >> 16) & 0xFF
    self.tg = (self.tick_c >> 8) & 0xFF
    self.tb = self.tick_c & 0xFF

    self.or_ = min(255, br + 8)
    self.og = min(255, bg + 12)
    self.ob = min(255, bb + 24)
    self.tick_off_c = rgb(self.or_, self.og, self.ob)

    # Slightly warmer subtle amber for the final tick (last 20%)
    self.wr = min(255, self.tr + 55)
    self.wg = max(0, self.tg - 10)
    self.wb = max(0, self.tb - 15)
    self.warn_c = rgb(self.wr, self.wg, self.wb)

    # 5 subtle countdown ticks (20% each of countdown duration)
    var w = width()
    self.tick_n = 5
    if w >= 44
      self.tick_w = 4
      self.tick_step = 8
    else
      self.tick_w = 3
      self.tick_step = 6
    end
    var total_tw = self.tick_n * self.tick_step - (self.tick_step - self.tick_w)
    self.tick_x0 = (w - total_tw) / 2

    self.cat_opts = {"mode": "wrap", "speed": self.speed, "holdMs": 550, "gap": 14, "repeat": 0}
    self.clue_opts = {"mode": "wrap", "speed": self.speed, "holdMs": 600, "gap": 18, "repeat": 0}
    self.list_opts = {"cap": 32768, "timeout": 15}
    self.page_opts = {"cap": 163840, "timeout": 15}

    self.months = ["jan", "feb", "mar", "apr", "may", "jun",
                   "jul", "aug", "sep", "oct", "nov", "dec"]
    self.rng = (now_ms() ^ (math.rand() & 0x7FFFFFFF) ^ 0x5A3C91E7) & 0x7FFFFFFF
    self.rng_seeded = false

    self.seasons = []
    self.total_weight = 0
    self.seasons_age = 0
    self.pool = []
    self.has_clue = false
    self.need_next = false
    self.visible = false
    self.phase = 0
    self.phase_ms = now_ms()

    self.cur_date = ""
    self.cur_val = ""
    self.cur_cat = ""
    self.cur_clue = ""
    self.pages = []
    self.page_ends = []
    self.card_small_runs = []
    self.val_x = 1
    self.date_x = max(1, w - 31)
    self.prev_cat_w = -1
    self.prev_clue_w = -1

    self.in_flight = false
    self.fetch_cd = 0
    self.fails = 0
    self.err_msg = "LOADING..."
    self.pend_yr = 0
    self.pend_mo = 0
  end

  def rand_n(n)
    if n <= 1 return 0 end
    if !self.rng_seeded && epoch_ms() > 0
      self.rng = (self.rng ^ int(epoch_ms() % 2147483647)) & 0x7FFFFFFF
      self.rng_seeded = true
    end
    self.rng = (self.rng * 1103515245 + 12345) & 0x7FFFFFFF
    var v = ((self.rng >> 10) ^ (math.rand() & 0x7FFFFFFF)) & 0x7FFFFFFF
    return v % n
  end

  def min_ym()
    var cy = year()
    var cm = month()
    if cy < 2020
      cy = 2026
      cm = 1
    end
    if cm < 1 cm = 1 end
    return (cy - self.years) * 100 + cm
  end

  def clean_html(raw)
    if raw == nil || raw == "" return "" end
    # 1. Strip HTML tags, converting <br> to space
    var out = ""
    var n = size(raw)
    var i = 0
    while i < n
      var lt = string.find(raw, "<", i)
      if lt < 0
        out += raw[i .. n - 1]
        break
      end
      if lt > i
        out += raw[i .. lt - 1]
      end
      var gt = string.find(raw, ">", lt + 1)
      if gt < 0 break end
      if lt + 2 < gt
        var t2 = string.toupper(raw[lt + 1 .. lt + 2])
        if t2 == "BR" out += " " end
      end
      i = gt + 1
    end

    # 2. Decode common HTML entities
    var dec = ""
    n = size(out)
    i = 0
    while i < n
      var amp = string.find(out, "&", i)
      if amp < 0
        dec += out[i .. n - 1]
        break
      end
      if amp > i
        dec += out[i .. amp - 1]
      end
      var semi = string.find(out, ";", amp + 1)
      if semi > amp && semi - amp <= 10
        var ent = out[amp + 1 .. semi - 1]
        if ent == "amp" dec += "&"
        elif ent == "quot" || ent == "ldquo" || ent == "rdquo" dec += "\""
        elif ent == "#039" || ent == "#39" || ent == "apos" || ent == "rsquo" || ent == "lsquo" dec += "'"
        elif ent == "lt" dec += "<"
        elif ent == "gt" dec += ">"
        elif ent == "nbsp" || ent == "#160" dec += " "
        elif ent == "mdash" || ent == "#8212" || ent == "ndash" || ent == "#8211" dec += "-"
        elif ent == "hellip" dec += "..."
        else dec += out[amp .. semi]
        end
        i = semi + 1
      else
        dec += "&"
        i = amp + 1
      end
    end

    # 3. Collapse whitespace and trim
    var res = ""
    var in_sp = true
    n = size(dec)
    for k : 0 .. n - 1
      var ch = dec[k]
      if ch == " " || ch == "\n" || ch == "\r" || ch == "\t"
        if !in_sp
          res += " "
          in_sp = true
        end
      else
        res += ch
        in_sp = false
      end
    end
    var rn = size(res)
    if rn > 0 && res[rn - 1] == " "
      res = rn > 1 ? res[0 .. rn - 2] : ""
    end
    return res
  end

  def build_pages(txt, w)
    var max_w = w - 2
    var words = []
    var n = size(txt)
    var i = 0
    while i < n
      var sp = string.find(txt, " ", i)
      if sp < 0
        if i < n words.push(txt[i .. n - 1]) end
        break
      end
      if sp > i words.push(txt[i .. sp - 1]) end
      i = sp + 1
    end

    var lines = []
    var cur = ""
    for wi : 0 .. size(words) - 1
      var wd = words[wi]
      if cur == ""
        if text_ink_width(wd) <= max_w
          cur = wd
        else
          # Split oversized token cleanly to fit within max_w
          var rem = wd
          while size(rem) > 0
            if text_ink_width(rem) <= max_w
              cur = rem
              break
            end
            var cut = size(rem) - 1
            while cut > 1 && text_ink_width(rem[0 .. cut - 1]) > max_w
              cut -= 1
            end
            lines.push(rem[0 .. cut - 1])
            rem = cut < size(rem) ? rem[cut .. size(rem) - 1] : ""
          end
        end
      else
        var cand = cur + " " + wd
        if text_ink_width(cand) <= max_w
          cur = cand
        else
          lines.push(cur)
          if text_ink_width(wd) <= max_w
            cur = wd
          else
            cur = ""
            var rem = wd
            while size(rem) > 0
              if text_ink_width(rem) <= max_w
                cur = rem
                break
              end
              var cut = size(rem) - 1
              while cut > 1 && text_ink_width(rem[0 .. cut - 1]) > max_w
                cut -= 1
              end
              lines.push(rem[0 .. cut - 1])
              rem = cut < size(rem) ? rem[cut .. size(rem) - 1] : ""
            end
          end
        end
      end
    end
    if cur != "" lines.push(cur) end
    if size(lines) == 0 lines.push(txt) end

    var pgs = []
    var wts = []
    var ln = size(lines)
    var li = 0
    while li < ln
      var l1 = lines[li]
      var l2 = (li + 1 < ln) ? lines[li + 1] : ""
      var x1 = max(0, (w - text_ink_width(l1)) / 2)
      if l2 != ""
        var x2 = max(0, (w - text_ink_width(l2)) / 2)
        pgs.push([l1, x1, 6, l2, x2, 13])
      else
        pgs.push([l1, x1, 9, "", 0, 13])
      end
      wts.push(max(12, size(l1) + size(l2)))
      li += 2
    end

    # Extra thinking margin on the final page
    var np = size(pgs)
    wts[np - 1] += 10
    var tot = 0
    for k : 0 .. np - 1
      tot += wts[k]
    end
    var ends = []
    var acc = 0
    for k : 0 .. np - 1
      acc += wts[k]
      if k == np - 1
        ends.push(self.dwell_ms)
      else
        ends.push(acc * self.dwell_ms / tot)
      end
    end
    self.pages = pgs
    self.page_ends = ends
  end

  def fetch_seasons()
    self.in_flight = true
    http.get("https://j-archive.com/listseasons.php",
             / b, st -> self.on_seasons(b, st), self.list_opts)
  end

  def on_seasons(body, status)
    self.in_flight = false
    if body == nil || status != 200
      self.fails += 1
      self.err_msg = status == 0 ? "NO NET" : "HTTP " + str(status)
      self.fetch_cd = min(60, 5 * self.fails)
      return
    end
    var cut = self.min_ym()
    var pos = string.find(body, "<div id=\"content\">")
    if pos < 0 pos = 0 end
    var bn = size(body)
    var list_s = []
    var wsum = 0
    var needle = "showseason.php?season="
    var nlen = size(needle)
    while pos < bn
      var idx = string.find(body, needle, pos)
      if idx < 0 break end
      var s0 = idx + nlen
      var q = string.find(body, "\"", s0)
      if q < 0 break end
      var sname = s0 < q ? body[s0 .. q - 1] : ""
      var tr_end = string.find(body, "</tr>", q)
      if tr_end < 0 tr_end = min(bn, q + 260) end
      var dm = re.match("^\\d+$", sname)
      if dm != nil && tr_end > q
        var row_s = body[q .. tr_end - 1]
        var rm = re.search("(\\d\\d\\d\\d)-(\\d\\d)-\\d\\d to (\\d\\d\\d\\d)-(\\d\\d)-\\d\\d", row_s)
        var gm = re.search("\\((\\d+) games? archived\\)", row_s)
        if rm != nil && gm != nil
          var end_ym = int(num(rm[3])) * 100 + int(num(rm[4]))
          var gcnt = int(num(gm[1]))
          if end_ym >= cut && gcnt > 0
            list_s.push([sname, gcnt])
            wsum += gcnt
          end
        end
      end
      pos = tr_end + 1
    end

    if size(list_s) == 0
      self.fails += 1
      self.err_msg = "NO SEASONS"
      self.fetch_cd = 15
      return
    end

    self.seasons = list_s
    self.total_weight = wsum
    self.seasons_age = 0
    self.fails = 0
    self.fetch_random_season()
  end

  def fetch_random_season()
    if size(self.seasons) == 0 || self.total_weight <= 0
      self.fetch_seasons()
      return
    end
    var r = self.rand_n(self.total_weight)
    var acc = 0
    var picked = self.seasons[0][0]
    for i : 0 .. size(self.seasons) - 1
      acc += self.seasons[i][1]
      if r < acc
        picked = self.seasons[i][0]
        break
      end
    end
    self.in_flight = true
    http.get("https://j-archive.com/showseason.php?season=" + picked,
             / b, st -> self.on_season(b, st), self.page_opts)
  end

  def on_season(body, status)
    self.in_flight = false
    if body == nil || status != 200
      self.fails += 1
      self.err_msg = status == 0 ? "NO NET" : "HTTP " + str(status)
      self.fetch_cd = min(45, 5 * self.fails)
      return
    end
    var cut = self.min_ym()
    var pos = string.find(body, "<div id=\"content\">")
    if pos < 0 pos = 0 end
    var bn = size(body)
    var needle = "showgame.php?game_id="
    var seen = 0
    var pick_id = nil
    var pick_yr = 0
    var pick_mo = 0

    while pos < bn
      var idx = string.find(body, needle, pos)
      if idx < 0 break end
      var ae = string.find(body, "</a>", idx)
      if ae < 0 break end
      var seg = body[idx .. ae - 1]
      var m = re.search("game_id=(\\d+)[^>]*>[^<]*?(\\d\\d\\d\\d)-(\\d\\d)-\\d\\d", seg)
      if m != nil
        var yr = int(num(m[2]))
        var mo = int(num(m[3]))
        if yr * 100 + mo >= cut && mo >= 1 && mo <= 12
          seen += 1
          if self.rand_n(seen) == 0
            pick_id = m[1]
            pick_yr = yr
            pick_mo = mo
          end
        end
      end
      pos = ae + 4
    end

    if pick_id == nil
      self.fetch_cd = 2
      return
    end

    self.fails = 0
    self.pend_yr = pick_yr
    self.pend_mo = pick_mo
    self.in_flight = true
    http.get("https://j-archive.com/showgame.php?game_id=" + pick_id,
             / b, st -> self.on_game(b, st), self.page_opts)
  end

  def on_game(body, status)
    self.in_flight = false
    if body == nil || status != 200
      self.fails += 1
      self.err_msg = status == 0 ? "NO NET" : "HTTP " + str(status)
      self.fetch_cd = min(45, 5 * self.fails)
      return
    end

    var bn = size(body)
    var pos_j = string.find(body, "id=\"jeopardy_round\"")
    var pos_dj = string.find(body, "id=\"double_jeopardy_round\"")
    var pos_fj = string.find(body, "id=\"final_jeopardy_round\"")
    if pos_fj < 0 pos_fj = bn end

    var cands = []
    var j_cats = []
    var dj_cats = []
    var cat_tag = "<td class=\"category_name\">"
    var cat_len = size(cat_tag)

    # Parse Jeopardy! Round categories & clues (NEVER _r responses)
    if pos_j >= 0
      var j_end = pos_dj >= 0 ? pos_dj : pos_fj
      var p = pos_j
      while size(j_cats) < 6 && p < j_end
        var cs = string.find(body, cat_tag, p)
        if cs < 0 || cs >= j_end break end
        var ce = string.find(body, "</td>", cs + cat_len)
        if ce < 0 || ce > j_end break end
        j_cats.push(body[cs + cat_len .. ce - 1])
        p = ce + 5
      end
      var cur = pos_j
      for r : 1 .. 5
        for c : 1 .. 6
          var key = "id=\"clue_J_" + str(c) + "_" + str(r) + "\" class=\"clue_text\">"
          var kpos = string.find(body, key, cur)
          if kpos < 0 || kpos >= j_end
            kpos = string.find(body, key, pos_j)
          end
          if kpos >= 0 && kpos < j_end
            var vs = kpos + size(key)
            var ve = string.find(body, "</td>", vs)
            if ve > vs && ve <= j_end
              var raw = body[vs .. ve - 1]
              if string.find(raw, "/media/") < 0 && raw != "="
                var up = string.toupper(raw)
                if string.find(up, "SEEN HERE") < 0 && string.find(up, "HEARD HERE") < 0 && string.find(up, "SHOWN HERE") < 0
                  cands.push([0, c - 1, r, raw])
                end
              end
              cur = ve + 5
            end
          end
        end
      end
    end

    # Parse Double Jeopardy! Round categories & clues (NEVER _r responses)
    if pos_dj >= 0
      var p = pos_dj
      while size(dj_cats) < 6 && p < pos_fj
        var cs = string.find(body, cat_tag, p)
        if cs < 0 || cs >= pos_fj break end
        var ce = string.find(body, "</td>", cs + cat_len)
        if ce < 0 || ce > pos_fj break end
        dj_cats.push(body[cs + cat_len .. ce - 1])
        p = ce + 5
      end
      var cur = pos_dj
      for r : 1 .. 5
        for c : 1 .. 6
          var key = "id=\"clue_DJ_" + str(c) + "_" + str(r) + "\" class=\"clue_text\">"
          var kpos = string.find(body, key, cur)
          if kpos < 0 || kpos >= pos_fj
            kpos = string.find(body, key, pos_dj)
          end
          if kpos >= 0 && kpos < pos_fj
            var vs = kpos + size(key)
            var ve = string.find(body, "</td>", vs)
            if ve > vs && ve <= pos_fj
              var raw = body[vs .. ve - 1]
              if string.find(raw, "/media/") < 0 && raw != "="
                var up = string.toupper(raw)
                if string.find(up, "SEEN HERE") < 0 && string.find(up, "HEARD HERE") < 0 && string.find(up, "SHOWN HERE") < 0
                  cands.push([1, c - 1, r, raw])
                end
              end
              cur = ve + 5
            end
          end
        end
      end
    end

    if size(cands) == 0
      self.fetch_cd = 2
      return
    end

    var date_lbl = settings.apply_case(self.months[self.pend_mo - 1] + " " + str(self.pend_yr))
    var want = size(self.pool) == 0 ? 6 : 4
    if want > size(cands) want = size(cands) end

    var added = 0
    while added < want && size(cands) > 0
      var idx = self.rand_n(size(cands))
      var item = cands[idx]
      cands.remove(idx)
      var is_dj = item[0]
      var ci = item[1]
      var row = item[2]
      var cats = is_dj == 1 ? dj_cats : j_cats
      if ci >= size(cats) continue end
      var cat_txt = settings.apply_case(self.clean_html(cats[ci]))
      var clue_txt = settings.apply_case(self.clean_html(item[3]))
      if size(cat_txt) == 0 || size(clue_txt) < 4 continue end
      var val_txt = "$" + str(row * (is_dj == 1 ? 400 : 200))
      var entry = [date_lbl, val_txt, cat_txt, clue_txt]
      var pn = size(self.pool)
      if pn == 0
        self.pool.push(entry)
      else
        var pos = self.rand_n(pn + 1)
        if pos >= pn
          self.pool.push(entry)
        else
          self.pool.insert(pos, entry)
        end
      end
      added += 1
    end

    while size(self.pool) > 24
      self.pool.remove(size(self.pool) - 1)
    end

    self.fails = 0
    if !self.has_clue && size(self.pool) > 0
      self.next_clue()
    end
    self.fetch_cd = size(self.pool) < 12 ? 6 : 15
  end

  def next_clue()
    var pn = size(self.pool)
    if pn == 0 return end
    # Prefer a clue from a different month/year than the one just shown
    var pick = 0
    for i : 0 .. pn - 1
      if self.pool[i][0] != self.cur_date
        pick = i
        break
      end
    end
    var entry = self.pool[pick]
    self.pool.remove(pick)

    self.cur_date = entry[0]
    self.cur_val = entry[1]
    var cat_s = entry[2]
    var ctxt = entry[3]

    var w = width()

    # Position value (left) and month/year (right) cleanly on Screen 1 top bar
    var vw = text_ink_width(self.cur_val)
    var dw = text_ink_width(self.cur_date)
    if 1 + vw + 2 + dw <= w - 1
      self.val_x = 1
      self.date_x = w - 1 - dw
    else
      self.val_x = 0
      self.date_x = max(vw + 1, w - dw)
    end

    # Ensure category width differs from previous so scroll_text resets cleanly
    var cat_w = text_width(cat_s)
    if cat_w == self.prev_cat_w
      cat_s += "①"
      cat_w = text_width(cat_s)
    end
    self.prev_cat_w = cat_w
    self.cur_cat = cat_s

    # Auto-bump category scroll speed if needed to finish within card duration
    var cat_spd = self.speed
    if cat_w > w
      var avail_ms = max(1000, self.card_ms - 900)
      var need_spd = (cat_w - w) * 100000 / (21 * avail_ms)
      if need_spd > cat_spd
        cat_spd = min(230, need_spd)
      end
    end
    self.cat_opts["speed"] = cat_spd

    # Build centered 2-line pages for Screen 2
    self.build_pages(ctxt, w)

    # Single-line scrolling fallback for 8px-tall displays
    var cw = text_width(ctxt)
    if cw == self.prev_clue_w
      ctxt += "①"
      cw = text_width(ctxt)
    end
    self.prev_clue_w = cw
    self.cur_clue = ctxt

    self.card_small_runs = [
      [self.cur_val, self.val_c], [" · ", self.sep_c],
      [self.cur_date, self.date_c], [" · ", self.sep_c],
      [self.cur_cat, self.cat_c]
    ]

    self.has_clue = true
    self.need_next = false
    self.phase = 0
    self.phase_ms = now_ms()
  end

  def loop()
    self.seasons_age += 1
    if self.in_flight return end
    if self.fetch_cd > 0
      self.fetch_cd -= 1
      return
    end
    if size(self.seasons) == 0 || self.seasons_age > 86400
      self.fetch_seasons()
    elif size(self.pool) < 12
      self.fetch_random_season()
    end
  end

  def duration()
    if !self.has_clue return 0 end
    var total = (self.card_ms + self.dwell_ms) * self.per_turn
    if total > 300000 total = 300000 end
    return total
  end

  def on_show()
    self.visible = true
    if (!self.has_clue || self.need_next) && size(self.pool) > 0
      self.next_clue()
    else
      self.phase = 0
      self.phase_ms = now_ms()
    end
  end

  def on_hide()
    self.visible = false
    if self.has_clue && (self.phase == 1 || (now_ms() - self.phase_ms) >= 2000)
      self.need_next = true
    end
  end

  def advance_input()
    if !self.has_clue return false end
    if self.phase == 0
      self.phase = 1
      self.phase_ms = now_ms()
      return true
    elif size(self.pool) > 0
      self.next_clue()
      return true
    end
    return false
  end

  def on_button(btn)
    if btn == "select" return self.advance_input() end
    return false
  end

  def on_knob(event)
    if event == "press" return self.advance_input() end
    return false
  end

  def draw()
    var w = width()
    var h = height()
    clear(self.bg_c)

    if !self.has_clue
      if h >= 16
        rect_fill(0, 0, w, 7, self.bg_hdr)
        line(0, 7, w - 1, 7, self.div_c)
        text(2, 6, "J!", self.val_c)
        text(13, 6, "ARCHIVE", self.cat_c)
        text(2, 13, self.err_msg, self.clue_c)
      else
        text(1, 6, "J! ...", self.val_c)
      end
      var sweep = (now_ms() / 180) % self.tick_n
      var ty = h - 1
      for i : 0 .. self.tick_n - 1
        var c = i == sweep ? self.tick_c : self.tick_off_c
        rect_fill(self.tick_x0 + i * self.tick_step, ty, self.tick_w, 1, c)
      end
      return
    end

    var el = now_ms() - self.phase_ms
    if el < 0 el = 0 end

    # Phase transitions: Screen 1 (Card) -> Screen 2 (2-line Clue + 5 Ticks) -> Next Clue Card
    if self.phase == 0 && el >= self.card_ms
      self.phase = 1
      self.phase_ms = now_ms()
      el = 0
    elif self.phase == 1 && el >= self.dwell_ms
      if size(self.pool) > 0
        self.next_clue()
      else
        self.phase = 0
        self.phase_ms = now_ms()
      end
      el = 0
    end

    if self.phase == 0
      # Screen 1: Dollar value, month & year, and category
      if h >= 16
        rect_fill(0, 0, w, 7, self.bg_hdr)
        text(self.val_x, 6, self.cur_val, self.val_c)
        text(self.date_x, 6, self.cur_date, self.date_c)
        line(0, 7, w - 1, 7, self.div_c)
        scroll_text(0, 14, w, self.cur_cat, self.cat_c, self.cat_opts)
      else
        scroll_text(0, 6, w, self.card_small_runs, self.cat_c, self.cat_opts)
      end
      return
    end

    # Screen 2: Two-line centered clue pages + 5 countdown ticks (20% each)
    if h >= 16
      var np = size(self.pages)
      if np > 0
        var pi = np - 1
        for k : 0 .. np - 1
          if el < self.page_ends[k]
            pi = k
            break
          end
        end
        var pg = self.pages[pi]
        text(pg[1], pg[2], pg[0], self.clue_c)
        if pg[3] != ""
          text(pg[4], pg[5], pg[3], self.clue_c)
        end
      end
    else
      scroll_text(0, 6, w, self.cur_clue, self.clue_c, self.clue_opts)
    end

    # 5 subtle countdown ticks (each tick = 20% of dwell_ms)
    var rem = self.dwell_ms - el
    if rem < 0 rem = 0 end
    var scaled = rem * 5
    var full = scaled / self.dwell_ms
    var frac = scaled % self.dwell_ms
    var low = full == 0
    var on_c = low ? self.warn_c : self.tick_c
    var ar = low ? self.wr : self.tr
    var ag = low ? self.wg : self.tg
    var ab = low ? self.wb : self.tb
    var ty = h - 1

    for i : 0 .. 4
      var c = self.tick_off_c
      if i < full
        c = on_c
      elif i == full && frac > 0
        var cr = self.or_ + (ar - self.or_) * frac / self.dwell_ms
        var cg = self.og + (ag - self.og) * frac / self.dwell_ms
        var cb = self.ob + (ab - self.ob) * frac / self.dwell_ms
        c = rgb(cr, cg, cb)
      end
      rect_fill(self.tick_x0 + i * self.tick_step, ty, self.tick_w, 1, c)
    end
  end
end

return Jeopardy()
