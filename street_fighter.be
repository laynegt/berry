# @name    Street Fighter II
# @desc    Animated Street Fighter II fights featuring all 8 original World Warriors with signature special moves
# @author  Antigravity
# @version 2.5
# @display 52x16
# @config  speed      slider "Fight speed"     default=100 min=50 max=160 step=10 unit=% help="Combat and animation speed"
# @config  stage_bg   slider "Stage brightness" default=55 min=0 max=100 step=5 unit=% help="Ambient stage backdrop intensity"
# @config  show_intro bool   "VS intro screen" default=true help="Show classic VS splash before each fight"
# @config  sfx        bool   "Arcade SFX"      default=false help="Play retro synth hit, special, and KO cues"
# @config  p1_lock    select "P1 fighter"      default=random options=random,ryu,ken,chunli,guile,ehonda,blanka,zangief,dhalsim help="Random or lock Player 1"
# @config  p2_lock    select "P2 fighter"      default=random options=random,ryu,ken,chunli,guile,ehonda,blanka,zangief,dhalsim help="Random or lock Player 2"

import math

class StreetFighter
  # Config values
  var speed_pct, stage_bg, show_intro, sfx, p1_lock, p2_lock

  # Static tables (built once in init, zero draw() allocations)
  var names, short_names, win_lbls, rd_lbls, accents, sfx_maps

  # Match & phase state
  var rng, phase, phase_ms, last_ms, round_num
  var stage_id, stage_flip, winner, shake_ms, strobe_ms
  var pending_sfx, sfx_tid
  var rec_w, rec_l, match_num, match_logged
  var log_pending, log_w, log_l, log_rw, log_rl

  # Fighter state (2-element fixed lists: index 0 = P1, index 1 = P2)
  var fid, fx, fy, fvx, fvy, fdir
  var fhp, fdmg, fwins
  var fst, fstm, fdur, fhit, fhit2, fcd, fai, fspec, fchg

  # Projectile pool (2 slots: 0 = P1, 1 = P2)
  var pact, px, py, pvx, pkind

  # Spark / VFX pool (4 fixed slots)
  var sact, sx, sy, st, skind

  def init()
    self.speed_pct = int(store.get("speed"))
    if self.speed_pct < 50 self.speed_pct = 50 end
    self.stage_bg = int(store.get("stage_bg"))
    self.show_intro = store.get("show_intro")
    self.sfx = store.get("sfx")
    self.p1_lock = self.parse_lock(store.get("p1_lock"))
    self.p2_lock = self.parse_lock(store.get("p2_lock"))

    self.names = ["RYU", "KEN", "CHUN-LI", "GUILE", "E.HONDA", "BLANKA", "ZANGIEF", "DHALSIM"]
    self.short_names = ["RYU", "KEN", "CHU", "GUI", "HON", "BLA", "ZAN", "DHA"]
    self.win_lbls = ["RYU WINS", "KEN WINS", "CHUN-LI WINS", "GUILE WINS", "HONDA WINS", "BLANKA WINS", "ZANGIEF WINS", "DHALSIM WINS"]
    self.rd_lbls = ["ROUND 1", "ROUND 2", "FINAL"]
    self.accents = [0xEE2828, 0xFF8818, 0x2880FF, 0xFFD820, 0x3090FF, 0x40E840, 0xE82020, 0xFF9810]

    # Pre-built synth cues: 0=hit, 1=block, 2=special, 3=ko, 4=fight
    self.sfx_maps = [
      {"song": "bpm 240\ninst s wave=chipnoise note=c5 attack=0 decay=65 sustain=0 volume=110\ns: %X..."},
      {"song": "bpm 240\ninst s wave=pulse duty=25 attack=0 decay=45 sustain=0 volume=85\ns: c5:1 g5:1"},
      {"song": "bpm 220\ninst s wave=saw cutoff=2400 attack=0 decay=120 sustain=0 volume=105\ns: c4:1 e4:1 g4:1 c5:2"},
      {"song": "bpm 160\ninst s wave=saw cutoff=1400 pitch=-24/220 attack=0 decay=260 sustain=0 volume=120\ns: g3:4"},
      {"song": "bpm 200\ninst s wave=pulse duty=50 attack=0 decay=90 sustain=0 volume=95\ns: c5:1 g5:1 c6:2"}
    ]

    var seed = now_ms()
    var ep = epoch_ms()
    if ep > 0 seed = seed ^ (ep & 0xFFFF) end
    self.rng = (seed ^ (math.rand() & 0x7FFFFFFF)) & 0x7FFFFFFF
    if self.rng == 0 self.rng = 1337 end

    self.fid = [0, 1]
    self.fx = [13.0, 38.0]
    self.fy = [14.0, 14.0]
    self.fvx = [0.0, 0.0]
    self.fvy = [0.0, 0.0]
    self.fdir = [1, -1]
    self.fhp = [100.0, 100.0]
    self.fdmg = [100.0, 100.0]
    self.fwins = [0, 0]
    self.fst = [0, 0]
    self.fstm = [0, 0]
    self.fdur = [0, 0]
    self.fhit = [false, false]
    self.fhit2 = [false, false]
    self.fcd = [0, 0]
    self.fai = [0, 0]
    self.fspec = [0, 0]
    self.fchg = [0, 0]

    self.pact = [false, false]
    self.px = [0.0, 0.0]
    self.py = [0.0, 0.0]
    self.pvx = [0.0, 0.0]
    self.pkind = [0, 0]

    self.sact = [false, false, false, false]
    self.sx = [0, 0, 0, 0]
    self.sy = [0, 0, 0, 0]
    self.st = [0, 0, 0, 0]
    self.skind = [0, 0, 0, 0]

    self.phase = 0
    self.phase_ms = now_ms()
    self.last_ms = now_ms()
    self.round_num = 1
    self.stage_id = 0
    self.stage_flip = 0
    self.winner = -1
    self.shake_ms = -1000
    self.strobe_ms = -1000
    self.pending_sfx = -1
    self.sfx_tid = nil
    self.rec_w = [0, 0, 0, 0, 0, 0, 0, 0]
    self.rec_l = [0, 0, 0, 0, 0, 0, 0, 0]
    self.match_num = 0
    self.match_logged = false
    self.log_pending = false
    self.log_w = -1
    self.log_l = -1
    self.log_rw = 0
    self.log_rl = 0

    self.start_match(true)
  end

  def setup()
    if self.sfx && sound.can("song")
      self.sfx_tid = timer.every(75, / -> self.drain_sfx())
    end
  end

  def loop()
    if !self.log_pending return end
    self.log_pending = false
    var res = "SF2 #" + str(self.match_num) + ": " + self.names[self.log_w] +
              " def. " + self.names[self.log_l] + " (" + str(self.log_rw) + "-" + str(self.log_rl) + ")"
    log(res)
    var rec_str = ""
    var j = 0
    while j < 8
      if j > 0 rec_str = rec_str + " " end
      rec_str = rec_str + self.short_names[j] + ":" + str(self.rec_w[j]) + "-" + str(self.rec_l[j])
      j += 1
    end
    log(rec_str)
  end

  def record_match()
    if self.match_logged return end
    if self.fwins[0] == 0 && self.fwins[1] == 0 return end
    self.match_logged = true
    var win_slot = 0
    if self.fwins[1] > self.fwins[0]
      win_slot = 1
    elif self.fwins[0] == self.fwins[1] && self.winner >= 0
      win_slot = self.winner
    end
    var lose_slot = 1 - win_slot
    var wid = self.fid[win_slot]
    var lid = self.fid[lose_slot]
    self.rec_w[wid] += 1
    self.rec_l[lid] += 1
    self.match_num += 1
    self.log_w = wid
    self.log_l = lid
    self.log_rw = self.fwins[win_slot]
    self.log_rl = self.fwins[lose_slot]
    self.log_pending = true
  end

  def drain_sfx()
    if self.pending_sfx < 0 return end
    var idx = self.pending_sfx
    self.pending_sfx = -1
    if !self.sfx || !sound.can("song") return end
    try
      sound.effect(self.sfx_maps[idx])
    except ..
    end
  end

  def queue_sfx(idx)
    if self.sfx && idx >= 0
      # Higher priority cues (KO=3, FIGHT=4) aren't overwritten by hit=0
      if self.pending_sfx < 3 || idx >= 3
        self.pending_sfx = idx
      end
    end
  end

  def parse_lock(s)
    if s == "ryu" return 0
    elif s == "ken" return 1
    elif s == "chunli" return 2
    elif s == "guile" return 3
    elif s == "ehonda" return 4
    elif s == "blanka" return 5
    elif s == "zangief" return 6
    elif s == "dhalsim" return 7 end
    return -1
  end

  def rand_n(n)
    self.rng = (self.rng * 1103515245 + 12345) & 0x7FFFFFFF
    var r = (self.rng >> 10) ^ (math.rand() & 0x7FFFFFFF)
    if r < 0 r = -r end
    return r % n
  end

  def dim(c, pct)
    if pct <= 0 return 0 end
    if pct >= 100 return c end
    var r = ((c >> 16) & 0xFF) * pct / 100
    var g = ((c >> 8) & 0xFF) * pct / 100
    var b = (c & 0xFF) * pct / 100
    return (r << 16) | (g << 8) | b
  end

  def duration()
    return 45000
  end

  def on_show()
    var now = now_ms()
    var away = now - self.last_ms
    self.last_ms = now
    if away > 5000 || self.fwins[0] >= 2 || self.fwins[1] >= 2
      if self.fwins[0] >= 2 || self.fwins[1] >= 2
        self.record_match()
      end
      self.start_match(true)
    end
  end

  def on_button(btn)
    if btn == "select"
      self.start_match(true)
      return true
    end
    return false
  end

  def on_knob(event)
    if event == "press"
      self.start_match(true)
      return true
    elif event == "left"
      var n1 = (self.fid[0] + 1) % 8
      if n1 == self.fid[1] n1 = (n1 + 1) % 8 end
      self.fid[0] = n1
      self.stage_id = n1
      self.reset_match_timers()
      return true
    elif event == "right"
      var n2 = (self.fid[1] + 1) % 8
      if n2 == self.fid[0] n2 = (n2 + 1) % 8 end
      self.fid[1] = n2
      self.stage_id = n2
      self.reset_match_timers()
      return true
    end
    return false
  end

  def reset_match_timers()
    self.round_num = 1
    self.fwins[0] = 0
    self.fwins[1] = 0
    self.winner = -1
    self.match_logged = false
    self.reset_round(self.show_intro ? 0 : 1)
  end

  def start_match(pick_new)
    var prev0 = self.fid[0]
    var prev1 = self.fid[1]
    if pick_new
      var c0 = self.p1_lock >= 0 ? self.p1_lock : self.rand_n(8)
      var c1 = self.p2_lock >= 0 ? self.p2_lock : self.rand_n(8)
      if self.p1_lock < 0 && self.p2_lock < 0
        # Avoid mirror matches and avoid repeating the exact same pair
        var tries = 0
        while (c1 == c0 || (c0 == prev0 && c1 == prev1) || (c0 == prev1 && c1 == prev0)) && tries < 12
          c0 = self.rand_n(8)
          c1 = self.rand_n(8)
          tries += 1
        end
        if c1 == c0 c1 = (c0 + 1 + self.rand_n(7)) % 8 end
      elif self.p2_lock < 0 && c1 == c0
        c1 = (c0 + 1 + self.rand_n(7)) % 8
      elif self.p1_lock < 0 && c0 == c1
        c0 = (c1 + 1 + self.rand_n(7)) % 8
      end
      self.fid[0] = c0
      self.fid[1] = c1
    end
    self.stage_flip = 1 - self.stage_flip
    self.stage_id = self.fid[self.stage_flip]
    self.reset_match_timers()
  end

  def reset_round(start_phase)
    var now = now_ms()
    var w = width()
    self.phase = start_phase
    self.phase_ms = now
    self.last_ms = now
    self.winner = -1
    self.fx[0] = 13.0
    self.fx[1] = (w - 14) * 1.0
    self.fy[0] = 14.0
    self.fy[1] = 14.0
    self.fvx[0] = 0.0
    self.fvx[1] = 0.0
    self.fvy[0] = 0.0
    self.fvy[1] = 0.0
    self.fdir[0] = 1
    self.fdir[1] = -1
    self.fhp[0] = 100.0
    self.fhp[1] = 100.0
    self.fdmg[0] = 100.0
    self.fdmg[1] = 100.0
    var i = 0
    while i < 2
      self.fst[i] = 0
      self.fstm[i] = now
      self.fdur[i] = 0
      self.fhit[i] = false
      self.fhit2[i] = false
      self.fcd[i] = now + 250
      self.fai[i] = now + 200 + self.rand_n(300)
      self.fspec[i] = 0
      self.fchg[i] = now - 1000
      self.pact[i] = false
      i += 1
    end
    var k = 0
    while k < 4
      self.sact[k] = false
      k += 1
    end
    if start_phase == 1
      self.queue_sfx(4)
    end
  end

  def spawn_spark(x, y, kind, now)
    var slot = 0
    var oldest = self.st[0]
    var i = 0
    while i < 4
      if !self.sact[i]
        slot = i
        break
      end
      if self.st[i] < oldest
        oldest = self.st[i]
        slot = i
      end
      i += 1
    end
    self.sact[slot] = true
    self.sx[slot] = x
    self.sy[slot] = y
    self.st[slot] = now
    self.skind[slot] = kind
  end

  def set_state(i, st, dur, now)
    self.fst[i] = st
    self.fstm[i] = now
    self.fdur[i] = dur
    self.fhit[i] = false
    self.fhit2[i] = false
  end

  # hit_tier: 0 = light/normal, 1 = heavy pop, 2 = knockdown (Shoryuken / SPD!)
  # returns true if blocked, false otherwise
  def apply_hit(att, def_i, dmg, kb, hit_tier, now)
    if self.phase != 2 || self.fst[def_i] == 12 return false end
    # Only Zangief's own SPD slam can hit a fighter held in state 13, and Zangief is armored mid-SPD
    var is_spd_slam = (self.fid[att] == 6 && self.fst[att] == 7 && self.fspec[att] == 1)
    if self.fst[def_i] == 13 && !is_spd_slam return false end
    if self.fid[def_i] == 6 && self.fst[def_i] == 7 && self.fspec[def_i] == 1 return false end
    var heavy = hit_tier >= 1
    var kd = hit_tier >= 2
    # Check if defender is blocking (state 3 = guard/crouch, or random block while idle/backing)
    var blocked = false
    var round_el = now - self.phase_ms
    var climax = round_el > 20000
    if self.fst[def_i] == 3
      blocked = true
    elif (self.fst[def_i] == 0 || self.fst[def_i] == 2) && !climax
      var blk_chance = 26
      if self.fhp[def_i] < 24 blk_chance = 38 end
      if self.rand_n(100) < blk_chance blocked = true end
    end

    var push_dir = self.fx[def_i] >= self.fx[att] ? 1.0 : -1.0
    var d_att = self.fx[def_i] - self.fx[att]
    if d_att < 0.0 d_att = -d_att end
    # Spawn spark at midpoint for melee, or directly on the defender for ranged/projectile hits
    var spark_x = d_att > 11.0 ? int(self.fx[def_i] - push_dir * 1.5) : int((self.fx[att] + self.fx[def_i]) * 0.5)
    var spark_y = int(self.fy[def_i]) - 5

    if blocked
      var chip = heavy ? 2.5 : 1.0
      self.fhp[def_i] -= chip
      if self.fhp[def_i] < 1.0 self.fhp[def_i] = 1.0 end
      self.fvx[def_i] = push_dir * (kb * 0.5)
      self.set_state(def_i, 9, 220, now)
      self.spawn_spark(spark_x, spark_y, 1, now)
      self.queue_sfx(1)
      return true
    else
      var final_dmg = climax ? dmg * 1.35 : dmg
      self.fhp[def_i] -= final_dmg
      self.fvx[def_i] = push_dir * kb
      if kd
        self.fvy[def_i] = -25.0
        self.shake_ms = now
        self.spawn_spark(spark_x, spark_y, 2, now)
      elif heavy
        self.fvy[def_i] = -14.0
        self.shake_ms = now
        self.spawn_spark(spark_x, spark_y, 2, now)
      else
        self.spawn_spark(spark_x, spark_y, 0, now)
      end
      self.queue_sfx(0)

      if self.fhp[def_i] <= 0.0
        self.fhp[def_i] = 0.0
        self.trigger_ko(att, def_i, now)
      elif kd
        self.set_state(def_i, 12, 1100, now)
      else
        self.set_state(def_i, 8, heavy ? 360 : 230, now)
      end
      return false
    end
  end

  def trigger_ko(win_i, lose_i, now)
    self.phase = 3
    self.phase_ms = now
    self.winner = win_i
    self.fwins[win_i] += 1
    self.strobe_ms = now
    self.shake_ms = now
    var push_dir = self.fx[lose_i] >= self.fx[win_i] ? 1.0 : -1.0
    self.fvx[lose_i] = push_dir * 22.0
    self.fvy[lose_i] = -21.0
    self.set_state(lose_i, 10, 5000, now)
    self.set_state(win_i, 11, 5000, now)
    self.fvx[win_i] = 0.0
    self.pact[0] = false
    self.pact[1] = false
    self.spawn_spark(int(self.fx[lose_i]), int(self.fy[lose_i]) - 5, 2, now)
    self.queue_sfx(3)
  end

  def start_special(i, opp, dist, now)
    var id = self.fid[i]
    var d = self.fdir[i]
    self.fvx[i] = 0.0
    self.queue_sfx(2)

    if id == 0
      # Ryu: Hadouken (sp=0, brief post-throw recovery freeze), Shoryuken (sp=1), Hurricane Kick (sp=2)
      var r0 = self.rand_n(100)
      if dist < 11.5 && r0 < 55
        self.fspec[i] = 1
        self.fvx[i] = d * 13.0
        self.fvy[i] = -26.0
        self.set_state(i, 7, 560, now)
      elif dist <= 18.0 && r0 < (dist < 11.5 ? 82 : 30)
        self.fspec[i] = 2
        self.fvx[i] = d * 28.0
        self.fvy[i] = 0.0
        self.fy[i] = 12.0
        self.set_state(i, 7, 580, now)
      else
        self.fspec[i] = 0
        self.set_state(i, 7, 680, now)
      end
    elif id == 1
      # Ken: Hadouken (sp=0, brief post-throw recovery freeze), Flaming Shoryuken (sp=1), Hurricane Kick (sp=2)
      var r1 = self.rand_n(100)
      if dist < 12.5 && r1 < 58
        self.fspec[i] = 1
        self.fvx[i] = d * 16.0
        self.fvy[i] = -28.0
        self.set_state(i, 7, 600, now)
      elif dist <= 19.0 && r1 < (dist < 12.5 ? 86 : 36)
        self.fspec[i] = 2
        self.fvx[i] = d * 30.0
        self.fvy[i] = 0.0
        self.fy[i] = 12.0
        self.set_state(i, 7, 580, now)
      else
        self.fspec[i] = 0
        self.set_state(i, 7, 700, now)
      end
    elif id == 2
      # Chun-Li: Lightning Kick flurry (sp=0) or upside-down Spinning Bird Kick (sp=1)
      if dist < 11.0 && self.rand_n(100) < 55
        self.fspec[i] = 0
        self.fvx[i] = d * 4.0
        self.set_state(i, 7, 620, now)
      else
        self.fspec[i] = 1
        self.fvx[i] = d * 27.0
        self.fvy[i] = 0.0
        self.fy[i] = 12.0
        self.set_state(i, 7, 580, now)
      end
    elif id == 3
      # Guile: Sonic Boom (fast 330ms recovery, 630ms back-charge!) or big-arc Flash Kick
      var charged = (now - self.fchg[i]) >= 630
      if dist < 14.0 && self.rand_n(100) < 68
        self.fspec[i] = 1
        self.fvx[i] = d * 12.0
        self.fvy[i] = -27.0
        self.set_state(i, 7, 560, now)
      elif charged
        self.fspec[i] = 0
        self.set_state(i, 7, 330, now)
      elif dist < 10.5
        # Close range & uncharged: throw a fast normal instead of wasting a turn!
        self.fvx[i] = 0.0
        if self.rand_n(2) == 0
          self.set_state(i, 5, 220, now)
        else
          self.set_state(i, 6, 270, now)
        end
        return
      else
        # Mid/far & uncharged: step back to build Sonic Boom charge!
        self.fst[i] = 2
        self.fvx[i] = -d * 10.5
        return
      end
    elif id == 4
      # E. Honda: Hundred Hand Slap (extended reach!) or Flying Sumo Headbutt
      if dist < 15.0 && self.rand_n(100) < 58
        self.fspec[i] = 1
        self.set_state(i, 7, 640, now)
      else
        self.fspec[i] = 0
        self.fvx[i] = d * 36.0
        self.set_state(i, 7, 540, now)
      end
    elif id == 5
      # Blanka: Electric Thunder (sp=0, wider +2px range + knockdown!) or Blanka Ball (sp=1)
      if dist < 13.0 && self.rand_n(100) < 55
        self.fspec[i] = 0
        self.set_state(i, 7, 650, now)
      else
        self.fspec[i] = 1
        self.fvx[i] = d * 38.0
        self.fvy[i] = -8.0
        self.set_state(i, 7, 560, now)
      end
    elif id == 6
      # Zangief: Spinning Pile Driver attempt (connects <=11.5px grounded, else WHIFFS with heavy recovery!) or Double Lariat
      if dist <= 14.5 && self.rand_n(100) < 65
        if dist <= 11.5 && self.fy[opp] > 12.0 && self.fst[opp] != 12 && self.fst[opp] != 13
          self.fspec[i] = 1
          self.fvx[i] = 0.0
          self.fvy[i] = 0.0
          self.set_state(i, 7, 1020, now)
          # Immediately snatch opponent into SPD grabbed state (unblockable command grab!)
          self.fvx[opp] = 0.0
          self.fvy[opp] = 0.0
          self.set_state(opp, 13, 1050, now)
          self.spawn_spark(int((self.fx[i] + self.fx[opp]) * 0.5), 10, 1, now)
        else
          # Missed SPD! Stuck in long punishable whiff recovery (820ms)!
          self.fspec[i] = 2
          self.fvx[i] = 0.0
          self.fvy[i] = 0.0
          self.set_state(i, 7, 820, now)
        end
      else
        self.fspec[i] = 0
        self.fvx[i] = d * 15.0
        self.set_state(i, 7, 680, now)
      end
    else
      # Dhalsim: Yoga Fire (sp=0), Yoga Stretch (sp=1), Yoga Flame (sp=2), Yoga Slide (sp=3)
      var r7 = self.rand_n(100)
      if dist <= 13.0 && r7 < 55
        self.fspec[i] = 2
        self.set_state(i, 7, 580, now)
      elif dist >= 8.0 && dist <= 15.0 && r7 < (dist <= 13.0 ? 75 : 26)
        self.fspec[i] = 3
        self.fvx[i] = d * 25.0
        self.fvy[i] = 0.0
        self.set_state(i, 7, 680, now)
      elif dist >= 9.0 && dist <= 22.0 && r7 < (dist <= 13.0 ? 90 : 68)
        self.fspec[i] = 1
        self.set_state(i, 7, 520, now)
      else
        self.fspec[i] = 0
        self.set_state(i, 7, 740, now)
      end
    end
    var is_proj_move = (self.fspec[i] == 0 && (id == 0 || id == 1 || id == 3 || id == 7))
    if id == 3 && self.fspec[i] == 0
      self.fcd[i] = now + 520 + self.rand_n(320)
    else
      self.fcd[i] = now + (is_proj_move ? 720 : 950) + self.rand_n(is_proj_move ? 450 : 550)
    end
  end

  def step_sim(now)
    var raw_dt = now - self.last_ms
    self.last_ms = now
    if raw_dt <= 0 return end
    if raw_dt > 80 raw_dt = 80 end
    var dt = (raw_dt * self.speed_pct) / 100000.0

    # Smooth damage lag bar decay
    var i = 0
    while i < 2
      if self.fdmg[i] > self.fhp[i]
        self.fdmg[i] -= 28.0 * dt
        if self.fdmg[i] < self.fhp[i] self.fdmg[i] = self.fhp[i] end
      else
        self.fdmg[i] = self.fhp[i]
      end
      i += 1
    end

    # Expire sparks
    var k = 0
    while k < 4
      if self.sact[k] && (now - self.st[k] > 280)
        self.sact[k] = false
      end
      k += 1
    end

    # Phase 0: VS Intro
    if self.phase == 0
      if now - self.phase_ms >= 2200
        self.phase = 1
        self.phase_ms = now
        self.queue_sfx(4)
      end
      return
    end

    # Phase 1: Round Start ("ROUND X" -> "FIGHT!" + HP bar fill)
    if self.phase == 1
      if now - self.phase_ms >= 1200
        self.phase = 2
        self.phase_ms = now
      end
      return
    end

    # Phase 3: KO / Victory celebration
    if self.phase == 3
      # Animate defeated fighter flying/bouncing onto the floor
      var lose_i = 1 - self.winner
      if self.fy[lose_i] < 14.0 || self.fvy[lose_i] != 0.0
        self.fx[lose_i] += self.fvx[lose_i] * dt
        self.fy[lose_i] += self.fvy[lose_i] * dt
        self.fvy[lose_i] += 95.0 * dt
        if self.fy[lose_i] < 10.5 self.fy[lose_i] = 10.5 end
        if self.fy[lose_i] >= 14.0
          self.fy[lose_i] = 14.0
          if self.fvy[lose_i] > 12.0
            self.fvy[lose_i] = -self.fvy[lose_i] * 0.32
            self.fvx[lose_i] = self.fvx[lose_i] * 0.45
          else
            self.fvy[lose_i] = 0.0
            self.fvx[lose_i] = 0.0
          end
        end
        self.fx[lose_i] = clamp(self.fx[lose_i], 4.0, (width() - 5) * 1.0)
      end
      # Best-of-3: first to 2 round wins takes the match, otherwise start the next round!
      var match_over = (self.fwins[0] >= 2 || self.fwins[1] >= 2)
      if match_over
        self.record_match()
        if now - self.phase_ms >= 3000
          self.start_match(true)
        end
      elif now - self.phase_ms >= 2200
        self.round_num += 1
        self.reset_round(1)
      end
      return
    end

    # Phase 2: Active Combat! (anti-stalemate time-over at 35s per round)
    var round_el = now - self.phase_ms
    if round_el >= 35000
      if self.fhp[0] >= self.fhp[1]
        self.fhp[1] = 0.0
        self.trigger_ko(0, 1, now)
      else
        self.fhp[0] = 0.0
        self.trigger_ko(1, 0, now)
      end
      return
    end

    var w_max = (width() - 5) * 1.0
    var climax = round_el > 20000

    # Update each fighter
    i = 0
    while i < 2
      var opp = 1 - i
      var dx = self.fx[opp] - self.fx[i]
      var dist = dx >= 0.0 ? dx : -dx
      var st = self.fst[i]
      var el = now - self.fstm[i]

      # Face opponent when grounded & neutral
      if (st == 0 || st == 1 || st == 2 || st == 3) && self.fy[i] >= 13.9
        self.fdir[i] = dx >= 0.0 ? 1 : -1
      end

      # End timed states (knockdown waits until settled on floor before standing up)
      if ((st == 3 || st == 5 || st == 6 || st == 7 || st == 8 || st == 9 || st == 13) && el >= self.fdur[i]) || (st == 12 && el >= self.fdur[i] && self.fy[i] >= 13.9)
        self.fst[i] = 0
        self.fstm[i] = now
        self.fvx[i] = 0.0
        if st == 12 self.fai[i] = now + 180 end
        st = 0
      end

      # Track forward movement to reset Guile's Sonic Boom charge!
      if st == 1 || (st == 4 && (self.fvx[i] * self.fdir[i]) > 0.0)
        self.fchg[i] = now
      end

      # Attack hit windows & projectile launches (Guile normals 20% faster startup; Dhalsim slower!)
      var p_start = self.fid[i] == 7 ? 135 : (self.fid[i] == 3 ? 76 : 95)
      var k_start = self.fid[i] == 7 ? 165 : (self.fid[i] == 3 ? 96 : 120)
      if st == 5 && !self.fhit[i] && el >= p_start
        self.fhit[i] = true
        var reach = self.fid[i] == 7 ? 11.5 : 8.0
        if dist <= reach && (self.fy[opp] > 9.0)
          self.apply_hit(i, opp, 6.5, 11.0, 0, now)
        end
      elif st == 6 && !self.fhit[i] && el >= k_start
        self.fhit[i] = true
        var reach = self.fid[i] == 7 ? 12.5 : 9.0
        if dist <= reach && (self.fy[opp] > 8.5)
          var k_dmg = self.fid[i] == 2 ? 7.65 : 8.5
          self.apply_hit(i, opp, k_dmg, 14.0, 0, now)
        end
      elif st == 4 && !self.fhit[i]
        if self.fid[i] == 2
          # Chun-Li j.MK: early active window, superior priority & extended reach (11px), -10% dmg!
          if self.fvy[i] > -8.0 && dist <= 11.0
            self.fhit[i] = true
            # High priority: beats enemy normals & air attacks cleanly!
            self.apply_hit(i, opp, 8.55, 15.5, 1, now)
          end
        elif self.fvy[i] > 2.0 && dist <= 8.0
          # Standard jump kick hit on descent
          self.fhit[i] = true
          self.apply_hit(i, opp, 8.0, 13.0, 0, now)
        end
      elif st == 7
        var id = self.fid[i]
        var sp = self.fspec[i]
        # Projectile launchers: Ryu(0) sp0, Ken(1) sp0, Guile(3) sp0, Dhalsim(7) sp0
        if (id == 0 && sp == 0) || (id == 1 && sp == 0) || (id == 3 && sp == 0) || (id == 7 && sp == 0)
          if !self.fhit[i] && el >= 140
            self.fhit[i] = true
            self.pact[i] = true
            self.px[i] = self.fx[i] + self.fdir[i] * 4.5
            self.py[i] = 10.0
            self.pvx[i] = self.fdir[i] * (id == 3 ? 33.0 : (id == 7 ? 24.0 : 29.0))
            self.pkind[i] = id == 3 ? 1 : (id == 7 ? 2 : 0)
          end
        elif id == 7 && sp == 1
          # Dhalsim Yoga Stretch punch/kick!
          if !self.fhit[i] && el >= 150 && dist <= 18.5
            self.fhit[i] = true
            self.apply_hit(i, opp, 11.5, 15.0, 1, now)
          end
        elif id == 7 && sp == 2
          # Dhalsim YOGA FLAME — roaring close-range fire breath that knocks down unblocked enemies!
          if !self.fhit[i] && el >= 130 && dist <= 11.5
            self.fhit[i] = true
            self.apply_hit(i, opp, 14.0, 21.0, 2, now)
          end
        elif id == 7 && sp == 3
          # Dhalsim YOGA SLIDE (~9px slide; recovery scales with how far/long he slid!)
          if el >= 340
            self.fvx[i] = 0.0
          elif el > 260
            self.fvx[i] = self.fvx[i] * 0.72
          end
          if !self.fhit[i] && el >= 60 && el < 350 && dist <= 9.5 && self.fy[opp] > 11.5
            self.fhit[i] = true
            self.apply_hit(i, opp, 11.5, 18.0, 2, now)
            self.fvx[i] = 0.0
            # Shorter slide -> shorter recovery; full-length slide -> heavy recovery!
            self.fdur[i] = el + 120 + (el * 220 / 340)
          end
        elif id == 5 && sp == 0
          # Blanka Electric Thunder (+2px wider range, 12.0 dmg & KNOCKDOWN on unblocked hit!)
          if !self.fhit[i] && el >= 130 && dist <= 13.0
            self.fhit[i] = true
            self.apply_hit(i, opp, 12.0, 20.0, 2, now)
          end
        elif id == 2 && sp == 0
          # Chun-Li Lightning Kick flurry (hits mid-animation)
          if !self.fhit[i] && el >= 140 && dist <= 10.5
            self.fhit[i] = true
            self.apply_hit(i, opp, 12.5, 14.0, 1, now)
          end
        elif id == 4 && sp == 1
          # E. Honda Hundred Hand Slap: 2 rapid hits (130ms + 360ms, 15.6 total) so he's plus on hit!
          if !self.fhit[i] && el >= 130 && dist <= 14.5
            self.fhit[i] = true
            self.apply_hit(i, opp, 7.8, 8.0, 1, now)
          elif !self.fhit2[i] && el >= 360 && dist <= 14.5
            self.fhit2[i] = true
            self.apply_hit(i, opp, 7.8, 15.0, 1, now)
          end
        elif id == 6 && sp == 1
          # Zangief SPINNING PILE DRIVER choreography: grab -> leap & spin -> plunge -> SLAM!
          var d6 = self.fdir[i]
          if el < 180
            # Snatch opponent across the gap into Zangief's bearhug
            var mid_x = (self.fx[i] + self.fx[opp]) * 0.5
            self.fx[i] += (mid_x - self.fx[i]) * 0.35
            self.fx[opp] += (self.fx[i] + d6 * 1.5 - self.fx[opp]) * 0.45
            self.fy[i] = 14.0
            self.fy[opp] = 14.0
          elif el < 480
            # Rocket upward spinning the inverted opponent high in the air!
            var t_up = (el - 180) / 300.0
            var inv_u = 1.0 - t_up
            var z_y = 14.0 - 4.2 * (1.0 - inv_u * inv_u)
            self.fy[i] = z_y
            self.fx[opp] = self.fx[i]
            self.fy[opp] = z_y
          elif el < 760
            # Spiraling downward plunge toward the mat!
            var t_dn = (el - 480) / 280.0
            var z_y = 9.8 + 4.2 * t_dn * t_dn
            self.fy[i] = z_y
            self.fx[opp] = self.fx[i]
            self.fy[opp] = z_y
          else
            # CRUNCH! Ground-shattering Piledriver slam!
            self.fy[i] = 14.0
            if !self.fhit[i]
              self.fhit[i] = true
              self.fy[opp] = 14.0
              self.fx[opp] = clamp(self.fx[i] + d6 * 2.0, 4.0, w_max)
              self.spawn_spark(int(self.fx[i]) - 3, 13, 2, now)
              self.spawn_spark(int(self.fx[i]) + 3, 13, 2, now)
              self.apply_hit(i, opp, 33.5, 19.0, 2, now)
            end
          end
        elif id == 6 && sp == 2
          # Zangief whiffed SPD — stuck in heavy punishable recovery frames!
          self.fvx[i] = 0.0
        elif id == 6
          # Zangief Double Lariat cyclone
          if !self.fhit[i] && el >= 130 && dist <= 11.0
            self.fhit[i] = true
            self.apply_hit(i, opp, 15.0, 22.0, 1, now)
          end
        elif (id == 0 || id == 1) && sp == 1
          # Ryu & Ken Dragon Punch (Shoryuken) — KNOCKS DOWN unblocked enemies!
          if !self.fhit[i] && el >= 70 && dist <= 10.5
            self.fhit[i] = true
            self.apply_hit(i, opp, 14.5, 24.0, 2, now)
          end
        elif id == 3 && sp == 1
          # Guile Flash Kick — larger sweeping range, boosted dmg & KNOCKS DOWN unblocked enemies!
          if !self.fhit[i] && el >= 70 && dist <= 13.0
            self.fhit[i] = true
            self.apply_hit(i, opp, 16.0, 23.0, 2, now)
          end
        else
          # Knockdown moving specials: Hurricane Kick, Spinning Bird Kick, Flying Headbutt (+20% dmg!), Blanka Ball!
          var is_glide = (((id == 0 || id == 1) && sp == 2) || (id == 2 && sp == 1))
          if is_glide
            if el < 480
              self.fy[i] = 12.0
              self.fvy[i] = 0.0
            else
              self.fvx[i] = self.fvx[i] * 0.85
            end
          end
          var reach_s = is_glide ? 9.5 : ((id == 4 && sp == 0) ? 10.5 : 9.0)
          if !self.fhit[i] && el >= 80 && dist <= reach_s
            self.fhit[i] = true
            var sp_dmg = (id == 4 && sp == 0) ? 16.2 : ((id == 5 && sp == 1) ? 12.0 : 13.5)
            var was_blk = self.apply_hit(i, opp, sp_dmg, 22.0, 2, now)
            if id == 5 && sp == 1
              # Blanka Ball rebound bounce; +180ms landing recovery when blocked!
              self.fvx[i] = -self.fdir[i] * 14.0
              self.fvy[i] = -14.0
              if was_blk
                var blk_end = el + 425
                if self.fdur[i] + 180 > blk_end
                  self.fdur[i] += 180
                else
                  self.fdur[i] = blk_end
                end
                self.fhit2[i] = true
              end
            end
          end
          # Stop Blanka's rebound slide cleanly once he lands in blocked recovery
          if id == 5 && sp == 1 && self.fhit2[i] && self.fy[i] >= 13.9 && self.fvy[i] == 0.0
            self.fvx[i] = 0.0
          end
        end
      end

      # AI decision making
      if (st == 0 || st == 1 || st == 2) && now >= self.fai[i]
        self.fai[i] = now + (climax ? 130 : 210) + self.rand_n(climax ? 170 : 280)
        var roll = self.rand_n(100)
        var id = self.fid[i]
        var walk_spd = id == 2 ? 15.5 : (id == 6 ? 10.0 : (id == 4 ? 11.2 : 12.5))

        # React to incoming enemy projectile (Dhalsim slides underneath! Others jump or block)
        if self.pact[opp]
          var pdx = self.fx[i] - self.px[opp]
          var pdist = pdx >= 0.0 ? pdx : -pdx
          var incoming = (pdx * self.pvx[opp]) > 0.0
          if incoming && id == 7 && pdist < 13.5 && pdist > 2.0 && roll < 75
            self.fspec[i] = 3
            self.fvx[i] = self.fdir[i] * 25.0
            self.fvy[i] = 0.0
            self.set_state(i, 7, 680, now)
            i += 1
            continue
          elif incoming && pdist < 13.0 && pdist > 3.0
            if roll < (id == 2 ? 62 : 48)
              self.fvx[i] = self.fdir[i] * (id == 5 ? 24.9 : (id == 2 ? 16.0 : 13.0))
              self.fvy[i] = id == 5 ? -68.0 : (id == 2 ? -31.5 : -26.0)
              self.set_state(i, 4, 700, now)
            else
              self.fvx[i] = 0.0
              self.set_state(i, 3, 320, now)
            end
            i += 1
            continue
          end
        end

        var can_spec = now >= self.fcd[i] && !self.pact[i]
        var guile_unready = (id == 3 && (now - self.fchg[i]) < 630)
        var spec_rate = climax ? 48 : 30
        var is_zoner = (id == 0 || id == 1 || id == 3 || id == 7)
        var near_wall = (self.fdir[i] > 0 && self.fx[i] < 9.5) || (self.fdir[i] < 0 && self.fx[i] > w_max - 5.5)

        # Guile signature anti-air Flash Kick reaction against jumping opponents!
        if id == 3 && self.fst[opp] == 4 && dist <= 15.0 && now >= self.fcd[i] && roll < 75
          self.fspec[i] = 1
          self.fvx[i] = self.fdir[i] * 12.0
          self.fvy[i] = -27.0
          self.set_state(i, 7, 560, now)
          self.fcd[i] = now + 850 + self.rand_n(450)
          self.queue_sfx(2)
          i += 1
          continue
        end

        if is_zoner
          # Projectile zoners (Ryu, Ken, Guile, Dhalsim) prefer mid/long range spacing!
          if dist > 23.0
            if can_spec && !guile_unready && roll < spec_rate + 28
              self.start_special(i, opp, dist, now)
            elif guile_unready && !near_wall && roll < 65
              # Guile holds/walks back to finish Sonic Boom charge
              self.fst[i] = 2
              self.fvx[i] = -self.fdir[i] * (walk_spd * 0.7)
            elif roll < 76
              self.fst[i] = 1
              self.fvx[i] = self.fdir[i] * (walk_spd * 0.85)
            else
              self.fst[i] = 0
              self.fvx[i] = 0.0
            end
          elif dist >= 13.0
            # Sweet-spot zoning distance: throw projectiles, hold spacing, or back up!
            if can_spec && !guile_unready && roll < spec_rate + 30
              self.start_special(i, opp, dist, now)
            elif !near_wall && roll < 70
              self.fst[i] = 2
              self.fvx[i] = -self.fdir[i] * (walk_spd * 0.85)
            elif roll < 86
              self.fst[i] = 0
              self.fvx[i] = 0.0
            else
              self.fst[i] = 1
              self.fvx[i] = self.fdir[i] * (walk_spd * 0.7)
            end
          else
            # Opponent got inside! Create space unless cornered, or punish with anti-air/strikes
            if !near_wall && roll < 44
              self.fst[i] = 2
              self.fvx[i] = -self.fdir[i] * (walk_spd * 1.05)
            elif !near_wall && roll < 60
              # Back-jump to escape pressure and reset zoning distance
              self.fvx[i] = -self.fdir[i] * 14.5
              self.fvy[i] = -24.0
              self.set_state(i, 4, 650, now)
            elif near_wall && roll < 28
              # Cornered: jump forward over opponent to escape the corner!
              self.fvx[i] = self.fdir[i] * 16.0
              self.fvy[i] = -26.0
              self.set_state(i, 4, 700, now)
            elif can_spec && roll < 78
              self.start_special(i, opp, dist, now)
            elif roll < 88
              self.fvx[i] = 0.0
              self.set_state(i, 5, id == 7 ? 340 : 240, now)
            elif roll < 95
              self.fvx[i] = 0.0
              self.set_state(i, 6, id == 7 ? 400 : 300, now)
            else
              self.fvx[i] = 0.0
              self.set_state(i, 3, 280, now)
            end
          end
        elif dist > 17.0
          if can_spec && roll < spec_rate
            self.start_special(i, opp, dist, now)
          elif roll < (id == 5 || id == 2 ? 60 : 78)
            self.fst[i] = 1
            self.fvx[i] = self.fdir[i] * walk_spd
          elif roll < (id == 5 || id == 2 ? 92 : 90)
            self.fvx[i] = self.fdir[i] * (id == 5 ? 24.9 : (id == 2 ? 16.5 : 15.0))
            self.fvy[i] = id == 5 ? -68.0 : (id == 2 ? -31.5 : -25.0)
            self.set_state(i, 4, 700, now)
          else
            self.fst[i] = 0
            self.fvx[i] = 0.0
          end
        elif dist > 9.0
          if can_spec && roll < spec_rate + 12
            self.start_special(i, opp, dist, now)
          elif roll < (id == 5 || id == 2 ? 48 : 62)
            self.fst[i] = 1
            self.fvx[i] = self.fdir[i] * walk_spd
          elif roll < (id == 5 || id == 2 ? 82 : 76)
            self.fvx[i] = self.fdir[i] * (id == 5 ? 23.5 : (id == 2 ? 16.0 : 13.0))
            self.fvy[i] = id == 5 ? -68.0 : (id == 2 ? -31.5 : -24.0)
            self.set_state(i, 4, 700, now)
          elif roll < 88
            self.fst[i] = 2
            self.fvx[i] = -self.fdir[i] * (walk_spd * 0.75)
          else
            self.fvx[i] = 0.0
            self.set_state(i, 6, 300, now)
          end
        else
          # Close range brawl!
          if can_spec && roll < spec_rate + 10
            self.start_special(i, opp, dist, now)
          elif roll < 52
            self.fvx[i] = 0.0
            self.set_state(i, 5, 250, now)
          elif roll < 76
            self.fvx[i] = 0.0
            self.set_state(i, 6, 310, now)
          elif roll < 88 && !climax
            self.fvx[i] = 0.0
            self.set_state(i, 3, 280, now)
          else
            self.fst[i] = 2
            self.fvx[i] = -self.fdir[i] * walk_spd
          end
        end
      end

      # Integrate position & gravity (skip standard gravity during SPD or horizontal glide kicks)
      var in_spd = (self.fst[i] == 13) || (self.fst[i] == 7 && self.fid[i] == 6 && self.fspec[i] == 1)
      var in_glide = (self.fst[i] == 7 && (((self.fid[i] == 0 || self.fid[i] == 1) && self.fspec[i] == 2) || (self.fid[i] == 2 && self.fspec[i] == 1)) && el < 480)
      if !in_spd
        self.fx[i] += self.fvx[i] * dt
        if !in_glide && (self.fy[i] < 14.0 || self.fvy[i] != 0.0)
          self.fy[i] += self.fvy[i] * dt
          var grav = 115.0
          if self.fst[i] == 4
            if self.fid[i] == 5 grav = 390.0
            elif self.fid[i] == 2 grav = 112.0 end
          end
          self.fvy[i] += grav * dt
          var ceil_y = (self.fst[i] == 4 && (self.fid[i] == 5 || self.fid[i] == 2)) ? 7.5 : 10.5
          if self.fy[i] < ceil_y
            self.fy[i] = ceil_y
            if self.fvy[i] < 0.0 self.fvy[i] = 0.0 end
          end
          if self.fy[i] >= 14.0
            self.fy[i] = 14.0
            if self.fst[i] == 12
              # Classic SF2 knockdown bounce on the mat!
              if self.fvy[i] > 11.0
                self.fvy[i] = -self.fvy[i] * 0.35
                self.fvx[i] = self.fvx[i] * 0.45
              else
                self.fvy[i] = 0.0
                self.fvx[i] = 0.0
              end
            else
              self.fvy[i] = 0.0
              if self.fst[i] == 4
                self.fst[i] = 0
                self.fvx[i] = 0.0
              end
            end
          end
        end
        if self.fy[i] > 14.0
          self.fy[i] = 14.0
          self.fvy[i] = 0.0
        end
      end

      # Frame-rate independent friction during hitstun/blockstun so knockback reads crisply
      if self.fst[i] == 8 || self.fst[i] == 9
        var damp = 1.0 - 4.5 * dt
        if damp < 0.72 damp = 0.72 end
        self.fvx[i] = self.fvx[i] * damp
      end

      # Arena bounds
      if self.fx[i] < 4.0 self.fx[i] = 4.0 end
      if self.fx[i] > w_max self.fx[i] = w_max end

      i += 1
    end

    # Soft body separation so fighters don't overlap identically on the floor (skip during SPD clinch)
    var sep = self.fx[1] - self.fx[0]
    var asep = sep >= 0.0 ? sep : -sep
    var spd_clinch = (self.fst[0] == 13 || self.fst[1] == 13)
    if !spd_clinch && asep < 6.0 && self.fy[0] > 11.5 && self.fy[1] > 11.5
      var push = (6.0 - asep) * 0.5
      if sep >= 0.0
        self.fx[0] -= push
        self.fx[1] += push
      else
        self.fx[0] += push
        self.fx[1] -= push
      end
      self.fx[0] = clamp(self.fx[0], 4.0, w_max)
      self.fx[1] = clamp(self.fx[1], 4.0, w_max)
    end

    # Update projectiles
    i = 0
    while i < 2
      if self.pact[i]
        self.px[i] += self.pvx[i] * dt
        if self.px[i] < -2.0 || self.px[i] > width() + 2.0
          self.pact[i] = false
        else
          # Check fireball vs fireball clash!
          var opp = 1 - i
          if self.pact[opp]
            var pd = self.px[i] - self.px[opp]
            if pd < 0.0 pd = -pd end
            if pd < 3.5
              self.spawn_spark(int((self.px[i] + self.px[opp]) * 0.5), 10, 2, now)
              self.pact[0] = false
              self.pact[1] = false
              self.shake_ms = now
              self.queue_sfx(2)
              break
            end
          end
          # Check projectile hitting opponent (passes over knocked-down, SPD, or sliding Dhalsim!)
          var odx = self.px[i] - self.fx[opp]
          if odx < 0.0 odx = -odx end
          var is_sliding = (self.fid[opp] == 7 && self.fst[opp] == 7 && self.fspec[opp] == 3)
          if odx < 3.5 && self.fy[opp] > 10.5 && self.fst[opp] != 12 && self.fst[opp] != 13 && !is_sliding
            self.pact[i] = false
            var p_dmg = self.pkind[i] == 1 ? 13.0 : 11.5
            self.apply_hit(i, opp, p_dmg, 34.0, 1, now)
          end
        end
      end
      i += 1
    end
  end

  def draw_stage(w, h, now, sx_off)
    var bg = self.stage_bg
    var sid = self.stage_id

    # Floor color per stage (always visible dimly even if bg low)
    var fl_pct = bg < 25 ? 25 : bg
    if sid == 0
      # Suzaku Castle (Ryu): twilight indigo, moon, pagoda silhouette, stone floor
      if bg > 0
        rect_fill(0, 3, w, 12, self.dim(0x101032, bg))
        rect_fill(0, 10, w, 5, self.dim(0x1E1438, bg))
        # Crescent moon
        var mc = self.dim(0xDDD8A8, bg)
        pixel(40 + sx_off, 4, mc)
        pixel(41 + sx_off, 4, mc)
        pixel(40 + sx_off, 5, mc)
        pixel(41 + sx_off, 6, mc)
        # Pagoda roofline silhouette
        var pc = self.dim(0x0A081C, bg)
        rect_fill(8 + sx_off, 9, 10, 5, pc)
        line(6 + sx_off, 9, 19 + sx_off, 9, self.dim(0x552230, bg))
        line(9 + sx_off, 7, 16 + sx_off, 7, self.dim(0x552230, bg))
      end
      rect_fill(0, h - 1, w, 1, self.dim(0x484860, fl_pct))
    elif sid == 1
      # Harbor Sunset (Ken): warm dusk gradient, shimmering water, wooden pier
      if bg > 0
        rect_fill(0, 3, w, 6, self.dim(0x1C143A, bg))
        rect_fill(0, 9, w, 3, self.dim(0x582418, bg))
        rect_fill(0, 12, w, 3, self.dim(0x102848, bg))
        var sh = (now / 260) % 4
        var wc = self.dim(0xD08030, bg)
        pixel(8 + sh + sx_off, 13, wc)
        pixel(24 - sh + sx_off, 12, wc)
        pixel(38 + sh + sx_off, 13, wc)
      end
      rect_fill(0, h - 1, w, 1, self.dim(0x684424, fl_pct))
    elif sid == 2
      # China Market (Chun-Li): dusk sky, glowing red/gold lanterns, cobblestones
      if bg > 0
        rect_fill(0, 3, w, 12, self.dim(0x1A1024, bg))
        var lc = self.dim(0xC82018, bg)
        var lg = self.dim(0xD89820, bg)
        var bob = ((now / 400) % 2)
        pixel(7 + sx_off, 4 + bob, lc)
        pixel(7 + sx_off, 5 + bob, lg)
        pixel(26 + sx_off, 5 - bob, lc)
        pixel(26 + sx_off, 6 - bob, lg)
        pixel(44 + sx_off, 4 + bob, lc)
        pixel(44 + sx_off, 5 + bob, lg)
      end
      rect_fill(0, h - 1, w, 1, self.dim(0x584C44, fl_pct))
    elif sid == 3
      # Air Force Base (Guile): evening tarmac, blinking runway beacons
      if bg > 0
        rect_fill(0, 3, w, 8, self.dim(0x10203C, bg))
        rect_fill(0, 11, w, 4, self.dim(0x202630, bg))
        var blink = ((now / 500) % 2) == 0
        var bc = self.dim(blink ? 0xD03020 : 0x401010, bg)
        pixel(6 + sx_off, 11, bc)
        pixel(26 + sx_off, 11, self.dim(blink ? 0x305020 : 0xD0B020, bg))
        pixel(46 + sx_off, 11, bc)
      end
      rect_fill(0, h - 1, w, 1, self.dim(0x464C54, fl_pct))
    elif sid == 4
      # Bathhouse (E. Honda): warm crimson wood wall, rising steam wisps, blue tile
      if bg > 0
        rect_fill(0, 3, w, 12, self.dim(0x2C1210, bg))
        var st_y = 11 - ((now / 240) % 7)
        var sc = self.dim(0x708090, bg)
        pixel(14 + sx_off, st_y, sc)
        pixel(35 + sx_off, 11 - (((now / 240) + 3) % 7), sc)
      end
      rect_fill(0, h - 1, w, 1, self.dim(0x2C5480, fl_pct))
    elif sid == 5
      # Amazon Jungle (Blanka): dark emerald canopy, pulsing fireflies, mossy earth
      if bg > 0
        rect_fill(0, 3, w, 12, self.dim(0x0A2210, bg))
        rect_fill(0, 3, 12, 3, self.dim(0x143C18, bg))
        rect_fill(w - 12, 3, 12, 3, self.dim(0x143C18, bg))
        var fc = self.dim(((now / 320) % 2) == 0 ? 0xB0D828 : 0x405810, bg)
        pixel(18 + sx_off, 7, fc)
        pixel(33 + sx_off, 6, fc)
      end
      rect_fill(0, h - 1, w, 1, self.dim(0x306824, fl_pct))
    elif sid == 6
      # Steel Factory (Zangief): iron foundry, pulsing orange furnace glow, grate floor
      if bg > 0
        rect_fill(0, 3, w, 12, self.dim(0x18161C, bg))
        var pulse = 60 + (((now / 180) % 4) * 10)
        var fc = self.dim(0x983010, bg * pulse / 100)
        rect_fill(16 + sx_off, 11, 20, 4, fc)
      end
      rect_fill(0, h - 1, w, 1, self.dim(0x52525C, fl_pct))
    else
      # Maharaja Palace (Dhalsim): burgundy temple, golden pillars, sandstone floor
      if bg > 0
        rect_fill(0, 3, w, 12, self.dim(0x2E0E14, bg))
        var pc = self.dim(0x704C18, bg)
        rect_fill(4 + sx_off, 4, 2, 11, pc)
        rect_fill(w - 6 + sx_off, 4, 2, 11, pc)
      end
      rect_fill(0, h - 1, w, 1, self.dim(0x785828, fl_pct))
    end
  end

  def draw_hud(w, now)
    # Classic SF2 Yellow-on-Red Health Bars draining inward toward center KO!
    var bar_w = 20
    var p1_x0 = 1
    var p2_x0 = w - 1 - bar_w

    # During ROUND_START, animate HP bars zipping from 0 -> 100%
    var fill_scale = 1.0
    if self.phase == 1
      fill_scale = (now - self.phase_ms) / 550.0
      if fill_scale > 1.0 fill_scale = 1.0 end
    end

    var p1_hp_w = int((self.fhp[0] * fill_scale * bar_w + 50.0) / 100.0)
    var p1_dm_w = int((self.fdmg[0] * fill_scale * bar_w + 50.0) / 100.0)
    var p2_hp_w = int((self.fhp[1] * fill_scale * bar_w + 50.0) / 100.0)
    var p2_dm_w = int((self.fdmg[1] * fill_scale * bar_w + 50.0) / 100.0)

    # Empty dark crimson tracks (2px tall: y=0..1)
    rect_fill(p1_x0, 0, bar_w, 1, 0x4A0808)
    rect_fill(p1_x0, 1, bar_w, 1, 0x2E0404)
    rect_fill(p2_x0, 0, bar_w, 1, 0x4A0808)
    rect_fill(p2_x0, 1, bar_w, 1, 0x2E0404)

    # P1 drains from LEFT to RIGHT (remaining bar anchors to RIGHT near center KO!)
    if p1_dm_w > p1_hp_w
      rect_fill(p1_x0 + bar_w - p1_dm_w, 0, p1_dm_w - p1_hp_w, 2, 0xFF1818)
    end
    if p1_hp_w > 0
      var p1_low = self.fhp[0] < 25.0 && ((now / 120) % 2) == 0
      rect_fill(p1_x0 + bar_w - p1_hp_w, 0, p1_hp_w, 1, p1_low ? 0xFF5020 : 0xFFEE20)
      rect_fill(p1_x0 + bar_w - p1_hp_w, 1, p1_hp_w, 1, p1_low ? 0xC82010 : 0xD89E00)
    end

    # P2 drains from RIGHT to LEFT (remaining bar anchors to LEFT near center KO!)
    if p2_dm_w > p2_hp_w
      rect_fill(p2_x0 + p2_hp_w, 0, p2_dm_w - p2_hp_w, 2, 0xFF1818)
    end
    if p2_hp_w > 0
      var p2_low = self.fhp[1] < 25.0 && ((now / 120) % 2) == 0
      rect_fill(p2_x0, 0, p2_hp_w, 1, p2_low ? 0xFF5020 : 0xFFEE20)
      rect_fill(p2_x0, 1, p2_hp_w, 1, p2_low ? 0xC82010 : 0xD89E00)
    end

    # Fighter accent corner pips & round win stars (separated from yellow bar)
    pixel(p1_x0, 2, self.accents[self.fid[0]])
    pixel(p1_x0 + 1, 2, self.accents[self.fid[0]])
    pixel(w - 2, 2, self.accents[self.fid[1]])
    pixel(w - 3, 2, self.accents[self.fid[1]])
    if self.fwins[0] >= 1 pixel(p1_x0 + bar_w - 2, 3, 0xFFD820) end
    if self.fwins[0] >= 2 pixel(p1_x0 + bar_w - 4, 3, 0xFFD820) end
    if self.fwins[1] >= 1 pixel(p2_x0 + 1, 3, 0xFFD820) end
    if self.fwins[1] >= 2 pixel(p2_x0 + 3, 3, 0xFFD820) end

    # Center mini "KO" emblem (3x3 K + 3x3 O centered at x=22..28, y=0..2)
    var cx = (w - 7) / 2
    var kc = (self.phase == 3 && ((now / 110) % 2) == 0) ? 0xFFFFFF : 0xFF3820
    var oc = (self.phase == 3 && ((now / 110) % 2) == 0) ? 0xFFEE20 : 0xFFD820
    # K
    pixel(cx, 0, kc) pixel(cx, 1, kc) pixel(cx, 2, kc)
    pixel(cx + 1, 1, kc) pixel(cx + 2, 0, kc) pixel(cx + 2, 2, kc)
    # O
    pixel(cx + 4, 0, oc) pixel(cx + 5, 0, oc) pixel(cx + 6, 0, oc)
    pixel(cx + 4, 1, oc) pixel(cx + 6, 1, oc)
    pixel(cx + 4, 2, oc) pixel(cx + 5, 2, oc) pixel(cx + 6, 2, oc)
  end

  def draw_fighter(idx, bx, by, dir, st, st_ms, now)
    var id = self.fid[idx]
    var el = now - st_ms
    var bob = (st == 0 || st == 1 || st == 2) ? ((now / 170 + idx) % 2) : 0
    var stride = (st == 1 || st == 2) ? ((now / 110) % 2) : 0
    var flash = ((st == 8 || st == 12) && el < 90)
    var sp = self.fspec[idx]

    # Character palettes: skin, hair, top, pants, accent, feet
    var c_skin = 0xF0B888
    var c_hair = 0x281810
    var c_top = 0xE8E8F4
    var c_pant = 0xD0D4E4
    var c_acc = 0xEE1C1C
    var c_foot = 0xF0B888
    var c_belt = 0x181820

    if id == 1
      # Ken
      c_hair = 0xFFD020 c_top = 0xE42020 c_pant = 0xB81414 c_acc = 0xF0B888
    elif id == 2
      # Chun-Li
      c_skin = 0xF4C298 c_hair = 0x382018 c_top = 0x1C64FF c_pant = 0x7A4A30 c_acc = 0xFFFFFF c_foot = 0xF0F0F8 c_belt = 0x1854D8
    elif id == 3
      # Guile
      c_hair = 0xFFE030 c_top = 0x446C28 c_pant = 0x305020 c_acc = 0x588034 c_foot = 0x282018 c_belt = 0x203414
    elif id == 4
      # E. Honda
      c_skin = 0xE8AA7A c_hair = 0x181820 c_top = 0xE8AA7A c_pant = 0x2068F0 c_acc = 0xEE2020 c_belt = 0xF0F0F8
    elif id == 5
      # Blanka
      c_skin = 0x32DC38 c_hair = 0xFF5C00 c_top = 0x28B830 c_pant = 0xD87820 c_acc = 0xFFD020 c_foot = 0x32DC38 c_belt = 0xB85810
    elif id == 6
      # Zangief
      c_skin = 0xE8A676 c_hair = 0x382010 c_top = 0xE8A676 c_pant = 0xE81C1C c_acc = 0xFFD020 c_foot = 0xE81C1C c_belt = 0xFFD020
    elif id == 7
      # Dhalsim
      c_skin = 0xBC7242 c_hair = 0xBC7242 c_top = 0xBC7242 c_pant = 0xF0C018 c_acc = 0xF0F0E0 c_foot = 0xBC7242 c_belt = 0xDD2020
    end

    if flash
      c_skin = 0xFFFFFF c_hair = 0xFFFFFF c_top = 0xFFFFFF c_pant = 0xFFFFFF c_acc = 0xFFEE80 c_foot = 0xFFFFFF c_belt = 0xFFFFFF
    end

    # --- SPECIAL FULL-BODY TRANSFORMATIONS ---

    # KO or Knockdown (tumbling mid-air -> flat on mat; knockdown rises near end!)
    if st == 10 || (st == 12 && el < 920)
      var ky = by
      if by >= 14
        rect_fill(bx - 3, ky - 1, 7, 2, c_top)
        rect_fill(bx - 4 * dir, ky - 1, 2, 2, c_skin)
        pixel(bx - 4 * dir, ky - 2, c_hair)
        rect_fill(bx + 2 * dir, ky, 2, 1, c_pant)
      else
        # Tumbling mid-air
        rect_fill(bx - 2, ky - 3, 5, 3, c_top)
        pixel(bx - 2 * dir, ky - 4, c_skin)
        pixel(bx - 2 * dir, ky - 5, c_hair)
        pixel(bx + 2 * dir, ky - 1, c_foot)
      end
      return
    end

    # Grabbed & spun upside-down in Zangief's Spinning Pile Driver!
    if st == 13
      if el < 180
        # Snatched into bearhug clinch (shaking slightly)
        var sh = ((now / 45) % 2) == 0 ? 0 : 1
        rect_fill(bx - 1 + sh, by - 6, 3, 4, c_top)
        pixel(bx + sh, by - 7, c_skin)
        pixel(bx + sh, by - 8, c_hair)
        pixel(bx - 1 + sh, by - 1, c_pant)
        pixel(bx + 1 + sh, by - 1, c_pant)
        pixel(bx - 1 + sh, by, c_foot)
        pixel(bx + 1 + sh, by, c_foot)
      else
        # UPSIDE DOWN & SPINNING 360° around Zangief!
        var ph = (now / 48) % 4
        var ox = ph == 0 ? 2 : (ph == 2 ? -2 : 0)
        var sx = bx + ox
        # Kicking feet & legs pointing UP at top!
        pixel(sx - 1, by - 7, c_foot)
        pixel(sx + 1, by - 7, c_foot)
        pixel(sx - 1, by - 6, c_pant)
        pixel(sx + 1, by - 6, c_pant)
        # Inverted torso & waist
        rect_fill(sx - 1, by - 5, 3, 1, c_belt)
        rect_fill(sx - 1, by - 4, 3, 2, c_top)
        # Head & hair pointing straight DOWN toward the mat!
        pixel(sx, by - 2, c_skin)
        pixel(sx, by - 1, c_hair)
        # Orbiting motion streak
        if ox != 0
          pixel(bx - ox, by - 5, 0xFFE850)
          pixel(bx - ox, by - 3, 0xFFFFFF)
        end
      end
      return
    end

    # Zangief SPINNING PILE DRIVER (grab -> mid-air spin -> power slam!)
    if st == 7 && id == 6 && sp == 1
      if el < 180
        # Reaching bearhug grab
        rect_fill(bx - 2, by - 6, 4, 3, c_skin)
        rect_fill(bx - 2, by - 3, 4, 1, c_belt)
        rect_fill(bx - 2, by - 2, 4, 1, c_pant)
        pixel(bx - 2, by - 1, c_skin) pixel(bx - 2, by, c_foot)
        pixel(bx + 1, by - 1, c_skin) pixel(bx + 1, by, c_foot)
        pixel(bx, by - 9, c_hair) pixel(bx, by - 8, c_hair) pixel(bx + dir, by - 7, c_skin)
        # Big grabbing arms wrapping forward!
        line(bx + dir, by - 5, bx + 4 * dir, by - 5, c_skin)
        pixel(bx + 4 * dir, by - 5, 0xE81C1C)
        line(bx + dir, by - 4, bx + 3 * dir, by - 4, c_skin)
      elif el < 760
        # Mid-air SPINNING PILE DRIVER vortex!
        var ph = (now / 48) % 4
        var body_c = (ph % 2 == 0) ? c_skin : 0xB87448
        # Spinning Zangief frame with tucked red boots & tight clinch
        rect_fill(bx - 1, by - 6, 3, 3, body_c)
        rect_fill(bx - 2, by - 3, 5, 1, c_belt)
        rect_fill(bx - 2, by - 2, 5, 1, c_pant)
        pixel(bx - 2, by - 1, c_foot)
        pixel(bx + 2, by - 1, c_foot)
        pixel(bx, by - 8, c_hair)
        pixel(bx, by - 7, ph < 2 ? c_skin : c_hair)
        # Swirling cyclone speed rings around the spinning pair!
        var ring_c1 = (ph % 2 == 0) ? 0xFFFFFF : 0xFFE030
        var ring_c2 = (ph % 2 == 0) ? 0xFF6020 : 0x80E8FF
        line(bx - 4, by - 4 + (ph % 2), bx - 3, by - 4 + (ph % 2), ring_c1)
        line(bx + 3, by - 5 + (ph % 2), bx + 4, by - 5 + (ph % 2), ring_c1)
        pixel(bx - 3, by - 2, ring_c2)
        pixel(bx + 3, by - 2, ring_c2)
        if el >= 480
          # Plunge speed lines shooting up as they plummet!
          pixel(bx - 3, by - 7, 0xFFFFFF)
          pixel(bx + 3, by - 7, 0xFF8820)
        end
      else
        # Ground-slam landing crouch pose + shockwave!
        rect_fill(bx - 2, by - 4, 4, 2, c_skin)
        rect_fill(bx - 2, by - 2, 4, 1, c_belt)
        rect_fill(bx - 2, by - 1, 4, 1, c_pant)
        pixel(bx - 3, by, c_foot)
        pixel(bx + 2, by, c_foot)
        pixel(bx, by - 7, c_hair)
        pixel(bx, by - 6, c_hair)
        pixel(bx + dir, by - 5, c_skin)
        # Wide slam arms + floor shockwave flash
        pixel(bx - 3, by - 3, 0xE81C1C)
        pixel(bx + 3, by - 3, 0xE81C1C)
        if el < 900
          line(bx - 5, by, bx - 4, by, 0xFFE040)
          line(bx + 3, by, bx + 4, by, 0xFFE040)
        end
      end
      return
    end

    # Dhalsim YOGA SLIDE (super-low rows 12-14 ducking cleanly under projectiles!)
    if st == 7 && id == 7 && sp == 3
      var ds = (now / 55) % 2
      # Long stretched front sliding leg along the floor (y=14)
      line(bx, by, bx + 4 * dir, by, c_skin)
      pixel(bx + 3 * dir, by, 0xFFD020)
      pixel(bx + 4 * dir, by, c_foot)
      # Low saffron shorts & tucked back hip
      rect_fill(bx - 1, by - 1, 3, 1, c_pant)
      pixel(bx - dir, by, c_belt)
      # Leaning-back low torso + white skull necklace
      pixel(bx - dir, by - 1, c_acc)
      pixel(bx - 2 * dir, by - 1, c_skin)
      # Bald head + red stripe ducked low at y=12 (well below y=9..11 projectiles!)
      pixel(bx - 2 * dir, by - 2, c_skin)
      pixel(bx - 3 * dir, by - 2, 0xEE2020)
      # Sliding floor dust trail
      pixel(bx - (3 + ds) * dir, by, 0xB89060)
      return
    end

    # Ryu & Ken HURRICANE KICK (Tatsumaki Senpukyaku — spinning horizontal karate kick!)
    if st == 7 && (id == 0 || id == 1) && sp == 2
      var kph = (now / 50) % 2
      var kd = kph == 0 ? dir : -dir
      # Head + red headband (Ryu) or blonde hair (Ken)
      pixel(bx, by - 7, id == 0 ? c_acc : c_hair)
      pixel(bx - kd, by - 7, c_hair)
      pixel(bx + kd, by - 6, c_skin)
      pixel(bx, by - 6, c_skin)
      # Spinning Gi torso & black belt
      rect_fill(bx - 1, by - 5, 3, 2, c_top)
      rect_fill(bx - 1, by - 3, 3, 1, c_belt)
      # Extended horizontal spinning kick leg + tucked back leg
      line(bx, by - 2, bx + 3 * kd, by - 2, c_pant)
      pixel(bx + 4 * kd, by - 2, c_foot)
      pixel(bx - kd, by - 1, c_pant)
      pixel(bx - kd, by, c_foot)
      # Swirling hurricane wind streaks
      var wc = id == 1 ? (kph == 0 ? 0xFFE840 : 0xFF7010) : (kph == 0 ? 0xFFFFFF : 0x70E0FF)
      line(bx - 2 * kd, by - 2, bx - 4 * kd, by - 2, wc)
      pixel(bx - 3 * kd, by - 4, 0xFFFFFF)
      pixel(bx + 3 * kd, by - 4, wc)
      return
    end

    # Chun-Li SPINNING BIRD KICK (upside-down helicopter split kick!)
    if st == 7 && id == 2 && sp == 1
      var cph = (now / 45) % 2
      var span = cph == 0 ? 4 : 3
      # Wide horizontal spinning split legs at TOP with white boots!
      line(bx - span, by - 6, bx + span, by - 6, c_pant)
      pixel(bx - span, by - 6, c_foot)
      pixel(bx + span, by - 6, c_foot)
      # Cyan/white helicopter blur arcs around spinning legs
      var hc = cph == 0 ? 0x80E8FF : 0xFFFFFF
      pixel(bx - span - 1, by - 6, hc)
      pixel(bx + span + 1, by - 6, hc)
      pixel(bx - 2, by - 7, 0x40A0FF)
      pixel(bx + 2, by - 7, 0x40A0FF)
      # Inverted blue qipao torso + gold trim
      rect_fill(bx - 1, by - 5, 3, 3, c_top)
      pixel(bx, by - 4, 0xFFD020)
      # Head & iconic white hair buns pointing DOWN!
      pixel(bx, by - 2, c_skin)
      pixel(bx - 1, by - 1, c_acc)
      pixel(bx + 1, by - 1, c_acc)
      pixel(bx, by - 1, c_hair)
      return
    end

    # Blanka Rolling Attack (spinning green/orange ball; uncurls into crouched recovery on blocked landing!)
    if st == 7 && id == 5 && sp == 1 && !(self.fhit2[idx] && by >= 14 && self.fvy[idx] == 0.0)
      var r_ph = (now / 45) % 2
      circle_fill(bx, by - 4, 2, r_ph == 0 ? 0x32DC38 : 0xFF6000)
      pixel(bx, by - 4, 0xFFFF80)
      pixel(bx - 3 * dir, by - 4, 0x30A030)
      pixel(bx - 4 * dir, by - 3, 0xFF8800)
      return
    end

    # E. Honda Sumo Headbutt (horizontal flying torpedo!)
    if st == 7 && id == 4 && sp == 0
      rect_fill(bx - 3, by - 5, 7, 3, c_skin)
      pixel(bx + 3 * dir, by - 5, c_hair)
      pixel(bx + 3 * dir, by - 4, c_acc)
      rect_fill(bx - 1, by - 5, 2, 3, c_pant)
      pixel(bx - 1, by - 4, c_belt)
      # Speed lines trailing behind
      var sl = (now / 55) % 2
      line(bx - 4 * dir, by - 5, bx - (6 + sl) * dir, by - 5, 0xFFFFFF)
      line(bx - 4 * dir, by - 3, bx - (7 - sl) * dir, by - 3, 0x80D0FF)
      return
    end

    # Crouch / Guard / Knockdown-recovery vertical offset
    var cy = (st == 3 || st == 9 || st == 12 || (st == 7 && id == 5 && sp == 0)) ? 2 : 0
    var y = by + cy
    var is_heavy = (id == 4 || id == 6)
    var is_tall = (id == 6)

    # --- LEGS & FEET ---
    if st == 4
      if id == 2
        # Chun-Li extended jumping medium kick (j.MK) with long reach!
        pixel(bx - dir, by - 2, c_pant)
        pixel(bx - dir, by - 1, c_foot)
        line(bx + dir, by - 2, bx + 3 * dir, by - 2, c_pant)
        pixel(bx + 4 * dir, by - 2, c_foot)
        if el > 120 pixel(bx + 5 * dir, by - 2, 0x90E8FF) end
      else
        # Standard jumping legs (tucked / flying jump kick!)
        pixel(bx - dir, by - 2, c_pant)
        pixel(bx - dir, by - 1, c_foot)
        pixel(bx + dir, by - 2, c_pant)
        pixel(bx + 2 * dir, by - 2, c_pant)
        pixel(bx + 3 * dir, by - 2, c_foot)
      end
    elif st == 6
      # High/Mid Kick!
      pixel(bx - dir, by - 2, c_pant)
      pixel(bx - dir, by - 1, c_pant)
      pixel(bx - dir, by, c_foot)
      line(bx, by - 3, bx + 3 * dir, by - 4, c_pant)
      pixel(bx + 4 * dir, by - 4, c_foot)
    elif st == 7 && id == 2 && sp == 0
      # Chun-Li LIGHTNING KICK flurry!
      pixel(bx - dir, by - 2, c_pant)
      pixel(bx - dir, by - 1, c_pant)
      pixel(bx - dir, by, c_foot)
      var kf = (now / 40) % 3
      var kc1 = 0x80E8FF
      var kc2 = 0xFFFFFF
      line(bx + dir, by - 4, bx + 4 * dir, by - 5 + kf, kc1)
      pixel(bx + 5 * dir, by - 5 + kf, kc2)
      pixel(bx + 3 * dir, by - 2 - kf, kc1)
      pixel(bx + 4 * dir, by - 3 + ((kf + 1) % 3), 0x40A0FF)
    elif st == 7 && id == 3 && sp == 1
      # Guile FLASH KICK — huge prominent sweeping golden-white crescent arc!
      pixel(bx, by - 3, c_pant)
      pixel(bx + dir, by - 5, c_pant)
      pixel(bx + 2 * dir, by - 6, c_foot)
      var fk = (now / 50) % 2
      var c_hi = fk == 0 ? 0xFFFFFF : 0xFFFF90
      var c_mid = fk == 0 ? 0xFFEE20 : 0xFFD010
      var c_out = 0xFF7800
      # Outer golden-orange crescent sweep (bx-1 .. bx+6, by-9 .. by-1)
      line(bx - dir, by - 9, bx + 2 * dir, by - 9, c_out)
      line(bx + 2 * dir, by - 9, bx + 5 * dir, by - 7, c_out)
      line(bx + 5 * dir, by - 7, bx + 6 * dir, by - 3, c_out)
      pixel(bx + 5 * dir, by - 2, c_out)
      # Bright golden crescent body
      line(bx, by - 8, bx + 3 * dir, by - 8, c_mid)
      line(bx + 3 * dir, by - 8, bx + 5 * dir, by - 5, c_mid)
      line(bx + 5 * dir, by - 5, bx + 5 * dir, by - 2, c_mid)
      pixel(bx + 4 * dir, by - 1, c_mid)
      # Razor-sharp white-hot inner leading edge
      line(bx + dir, by - 7, bx + 3 * dir, by - 7, c_hi)
      line(bx + 3 * dir, by - 6, bx + 4 * dir, by - 4, c_hi)
      pixel(bx + 4 * dir, by - 3, c_hi)
    elif id == 4
      # E. Honda traditional wide bent-knee sumo stance (shiko-dachi!)
      var l_lift = (st == 1 || st == 2) && stride == 1 ? 1 : 0
      var r_lift = (st == 1 || st == 2) && stride == 0 ? 1 : 0
      # Wide back sumo leg planted out at bx - 3
      pixel(bx - 2, by - 2, c_skin)
      pixel(bx - 3, by - 1 - l_lift, c_skin)
      pixel(bx - 3, by - l_lift, c_foot)
      # Wide front sumo leg planted out at bx + 3
      pixel(bx + 2, by - 2, c_skin)
      pixel(bx + 3, by - 1 - r_lift, c_skin)
      pixel(bx + 3, by - r_lift, c_foot)
    else
      # Standard standing / walking / crouching legs
      var l_off = stride == 0 ? 1 : 2
      var r_off = stride == 0 ? 1 : 0
      if cy == 0
        pixel(bx - l_off * dir, by - 2, c_pant)
        pixel(bx - l_off * dir, by - 1, c_pant)
        pixel(bx - l_off * dir, by, c_foot)
        pixel(bx + (1 + r_off) * dir, by - 2, c_pant)
        pixel(bx + (1 + r_off) * dir, by - 1, c_pant)
        pixel(bx + (1 + r_off) * dir, by, c_foot)
      else
        pixel(bx - dir, by - 1, c_pant)
        pixel(bx - dir, by, c_foot)
        pixel(bx + 2 * dir, by - 1, c_pant)
        pixel(bx + 2 * dir, by, c_foot)
      end
    end

    # --- TORSO & WAIST ---
    var ty = y - 6 + bob
    if st == 7 && id == 6 && sp == 0
      # Zangief DOUBLE LARIAT spinning torso & outstretched arms!
      var spin = (now / 55) % 2
      rect_fill(bx - 1, ty, 3, 4, spin == 0 ? c_skin : 0xB87448)
      rect_fill(bx - 1, ty + 3, 3, 1, c_belt)
      rect_fill(bx - 1, ty + 4, 3, 1, c_pant)
      # Wide outstretched spinning arms both sides!
      line(bx - 4, ty + 1, bx + 4, ty + 1, c_skin)
      pixel(bx - 5, ty + 1, 0xE81C1C)
      pixel(bx + 5, ty + 1, 0xE81C1C)
      # Swirling cyclone wind streaks
      var wc = spin == 0 ? 0xFFFFFF : 0xFF6040
      pixel(bx - 4, ty, wc)
      pixel(bx + 4, ty + 2, wc)
      pixel(bx - 3, ty + 3, 0xA0D8FF)
      pixel(bx + 3, ty - 1, 0xA0D8FF)
    else
      if is_heavy
        if id == 4
          # Broad centered 5px sumo torso + blue/white striped mawashi!
          rect_fill(bx - 2, ty, 5, 3, c_top)
          rect_fill(bx - 2, ty + 3, 5, 1, c_belt)
          rect_fill(bx - 2, ty + 4, 5, 1, c_pant)
          pixel(bx - 1, ty + 3, c_pant)
          pixel(bx + 1, ty + 3, c_pant)
          pixel(bx, ty + 4, c_belt)
        else
          rect_fill(bx - 2, ty, 4, 3, c_top)
          rect_fill(bx - 2, ty + 3, 4, 1, c_belt)
          rect_fill(bx - 2, ty + 4, 4, 1, c_pant)
          # Zangief chest hair/scar detail
          pixel(bx, ty + 1, 0xA05838)
        end
      else
        rect_fill(bx - 1, ty, 3, 3, c_top)
        rect_fill(bx - 1, ty + 3, 3, 1, c_belt)
        # Signature torso accents
        if id == 0 || id == 1
          # Gi V-neck chest skin
          pixel(bx + dir, ty, c_skin)
        elif id == 2
          # Chun-Li gold qipao trim
          pixel(bx, ty, 0xFFD020)
          pixel(bx, ty + 3, 0xFFD020)
        elif id == 7
          # Dhalsim iconic white skull necklace!
          pixel(bx - dir, ty, c_acc)
          pixel(bx, ty + 1, c_acc)
          pixel(bx + dir, ty, c_acc)
        end
      end
    end

    # --- HEAD & ICONIC HAIR/HEADBAND ---
    var hy = ty - (is_tall ? 3 : 2)
    # Face
    pixel(bx, hy + 1, c_skin)
    pixel(bx + dir, hy + 1, c_skin)

    if id == 0
      # Ryu: dark hair + bright RED HEADBAND + fluttering tail!
      pixel(bx - dir, hy, c_hair)
      pixel(bx, hy, c_hair)
      pixel(bx + dir, hy, c_hair)
      pixel(bx - dir, hy + 1, c_acc)
      pixel(bx, hy, c_acc)
      pixel(bx + dir, hy, c_acc)
      var tail_y = hy + ((now / 140) % 2)
      pixel(bx - 2 * dir, hy, c_acc)
      pixel(bx - 3 * dir, tail_y, 0xB81010)
    elif id == 1
      # Ken: lush bright blonde hair
      pixel(bx - 2 * dir, hy, c_hair)
      pixel(bx - dir, hy, c_hair)
      pixel(bx, hy, c_hair)
      pixel(bx + dir, hy, c_hair)
      pixel(bx - 2 * dir, hy + 1, 0xD89810)
      pixel(bx - dir, hy + 1, c_hair)
    elif id == 2
      # Chun-Li: dark hair + TWO WHITE OX-HORN BUNS!
      pixel(bx, hy, c_hair)
      pixel(bx - dir, hy, c_acc)
      pixel(bx - 2 * dir, hy, c_acc)
      pixel(bx + dir, hy, c_acc)
      pixel(bx - dir, hy + 1, 0xFFD020)
    elif id == 3
      # Guile: TALL WIDE YELLOW FLAT-TOP!
      pixel(bx - 2 * dir, hy - 1, c_hair)
      pixel(bx - dir, hy - 1, c_hair)
      pixel(bx, hy - 1, c_hair)
      pixel(bx + dir, hy - 1, c_hair)
      pixel(bx - dir, hy, 0xD8A810)
      pixel(bx, hy, c_hair)
      pixel(bx + dir, hy, c_hair)
    elif id == 4
      # E. Honda: topknot + red kabuki paint
      pixel(bx - dir, hy - 1, c_hair)
      pixel(bx, hy, c_hair)
      pixel(bx - dir, hy, c_hair)
      pixel(bx + dir, hy + 1, c_acc)
    elif id == 5
      # Blanka: wild spiky bright orange mane
      pixel(bx - 2 * dir, hy - 1, c_hair)
      pixel(bx - dir, hy - 1, 0xFF8800)
      pixel(bx, hy - 1, c_hair)
      pixel(bx - 2 * dir, hy, c_hair)
      pixel(bx - dir, hy, c_hair)
      pixel(bx, hy, 0xFF8800)
      pixel(bx - 2 * dir, hy + 1, c_hair)
    elif id == 6
      # Zangief: tall mohawk + beard
      pixel(bx, hy - 1, c_hair)
      pixel(bx - dir, hy, c_hair)
      pixel(bx, hy, c_hair)
      pixel(bx, hy + 2, c_hair)
      pixel(bx + dir, hy + 2, c_hair)
    else
      # Dhalsim: bald head + red war paint stripes
      pixel(bx - dir, hy, c_skin)
      pixel(bx, hy, 0xEE2020)
      pixel(bx + dir, hy, c_skin)
    end

    # --- ARMS & SPECIAL EFFECTS ---
    var c_fist = (id == 0) ? 0xEE2020 : (id == 6 ? 0xEE2020 : c_skin)
    if flash c_fist = 0xFFFFFF end

    if st == 5
      # Punching arm extended!
      line(bx + dir, ty + 1, bx + 3 * dir, ty + 1, c_skin)
      pixel(bx + 4 * dir, ty + 1, c_fist)
      if el < 130 pixel(bx + 5 * dir, ty + 1, 0xFFEE80) end
    elif st == 7 && id == 7 && sp == 2
      # Dhalsim YOGA FLAME — sustained billowing flame cone breathing straight ahead!
      var yf = (now / 45) % 2
      var flen = el < 160 ? (2 + el * 5 / 160) : (el < 440 ? 7 : 2 + (580 - el) * 5 / 140)
      if flen < 2 flen = 2 end
      if flen > 7 flen = 7 end
      # Inner white/yellow blazing core
      line(bx + 2 * dir, ty, bx + (1 + flen) * dir, ty, yf == 0 ? 0xFFFF80 : 0xFFD020)
      pixel(bx + 2 * dir, ty, 0xFFFFFF)
      # Billowing orange/red flame body expanding outward
      line(bx + 3 * dir, ty - 1, bx + (1 + flen) * dir, ty - 1, yf == 0 ? 0xFF6000 : 0xE82800)
      line(bx + 3 * dir, ty + 1, bx + (1 + flen) * dir, ty + 1, yf == 0 ? 0xE82800 : 0xFF6000)
      if flen >= 5
        pixel(bx + (flen) * dir, ty - 2 + yf, 0xD01800)
        pixel(bx + (flen + 1) * dir, ty + 1 - yf, 0xFF8800)
        pixel(bx + (flen + 2) * dir, ty, 0xFF4800)
      end
    elif st == 7 && id == 7 && sp == 1
      # Dhalsim YOGA STRETCH arm extending WAY across the arena!
      var ext = el < 260 ? (el * 13 / 260) : ((520 - el) * 13 / 260)
      if ext < 2 ext = 2 end
      if ext > 13 ext = 13 end
      line(bx + dir, ty + 1, bx + (1 + ext) * dir, ty + 1, c_skin)
      pixel(bx + (1 + ext) * dir, ty + 1, 0xFF9020)
      pixel(bx + (ext) * dir, ty + 1, 0xFFD820)
    elif st == 7 && ((id == 0 && sp == 1) || (id == 1 && sp == 1))
      # SHORYUKEN! Rising dragon uppercut (flaming for Ken!)
      line(bx + dir, ty, bx + dir, hy - 2, c_skin)
      pixel(bx + dir, hy - 3, c_fist)
      if id == 1
        # Blazing Shoryuken fire trail!
        var fl = (now / 50) % 2
        pixel(bx + 2 * dir, hy - 3, 0xFFFFFF)
        pixel(bx + dir, hy - 4, 0xFFFF40)
        pixel(bx + 2 * dir, hy - 1 - fl, 0xFF7000)
        pixel(bx, hy - 2 + fl, 0xFF4000)
        pixel(bx + 2 * dir, ty + 1, 0xD02000)
      else
        pixel(bx + 2 * dir, hy - 3, 0x80F0FF)
        pixel(bx + dir, hy - 4, 0xFFFFFF)
      end
    elif st == 7 && id == 4 && sp == 1
      # E. Honda HUNDRED HAND SLAP flurry reaching out past his body (bx+3..bx+7)!
      var hf = (now / 40) % 3
      var r_a = ty - 1 + hf
      var r_b = ty - 1 + ((hf + 1) % 3)
      var r_c = ty - 1 + ((hf + 2) % 3)
      # Rapidly thrusting arms & giant flashing open palms out to +7!
      line(bx + 3 * dir, r_a, bx + 6 * dir, r_a, c_skin)
      pixel(bx + 7 * dir, r_a, 0xFFFFFF)
      line(bx + 3 * dir, r_b, bx + 5 * dir, r_b, 0xFFD0A0)
      pixel(bx + 6 * dir, r_b, 0xFFFFFF)
      pixel(bx + 7 * dir, r_b, 0x90E0FF)
      pixel(bx + 3 * dir, r_c, 0x80D0FF)
      pixel(bx + 4 * dir, r_c, 0xFFD0A0)
      pixel(bx + 5 * dir, r_c, 0xFFFFFF)
    elif st == 7 && id == 6 && sp == 2
      # Zangief WHIFFED SPD — clutching empty air, wide open in heavy recovery!
      if el < 280
        line(bx + dir, ty + 1, bx + 4 * dir, ty + 1, c_skin)
        pixel(bx + 4 * dir, ty, 0xE81C1C)
        pixel(bx + 4 * dir, ty + 2, 0xE81C1C)
      else
        pixel(bx + 2 * dir, ty + 2, c_skin)
        pixel(bx + 3 * dir, ty + 2, 0xE81C1C)
        pixel(bx - 2 * dir, ty + 2, c_skin)
      end
    elif st == 7 && id == 5 && sp == 0
      # Blanka ELECTRIC THUNDER crackling yellow lightning arcs (+2px wider out to bx±6!)
      var ef = (now / 50) % 3
      var lc1 = ef == 0 ? 0xFFFFFF : 0xFFEE20
      var lc2 = ef == 1 ? 0xFFFF70 : 0xFFB000
      pixel(bx - 3, ty + ef, lc1)
      pixel(bx - 4, ty + 1 - (ef % 2), lc2)
      pixel(bx - 5, ty + ((ef + 1) % 3), lc1)
      pixel(bx - 6, ty + (ef % 2), lc2)
      pixel(bx + 3, ty + ((ef + 1) % 3), lc1)
      pixel(bx + 4, ty + (ef % 2), lc2)
      pixel(bx + 5, ty + ef, lc1)
      pixel(bx + 6, ty + 1 - (ef % 2), lc2)
      pixel(bx - 1 + ef, hy - 2, lc1)
      pixel(bx + 1 - ef, hy - 3, lc2)
      # Skeleton flash tint
      if ef == 0 pixel(bx, ty + 1, 0xFFFFA0) end
    elif st == 7 && ((id == 0 && sp == 0) || (id == 1 && sp == 0) || (id == 3 && sp == 0) || (id == 7 && sp == 0))
      # Fireball / Sonic Boom / Yoga Fire thrust pose!
      line(bx + dir, ty + 1, bx + 3 * dir, ty + 1, c_skin)
      var glow_c = id == 3 ? 0xFFE830 : (id == 7 ? 0xFF6000 : 0x40E8FF)
      if el < 190
        pixel(bx + 3 * dir, ty, glow_c)
        pixel(bx + 4 * dir, ty + 1, 0xFFFFFF)
        pixel(bx + 3 * dir, ty + 2, glow_c)
      end
    elif st == 11
      # Victory pose! Arms raised triumphantly!
      var vp = (now / 260) % 2
      pixel(bx - 2 * dir, hy - vp, c_fist)
      pixel(bx + 2 * dir, hy - vp, c_fist)
      pixel(bx - 2 * dir, hy + 1 - vp, c_skin)
      pixel(bx + 2 * dir, hy + 1 - vp, c_skin)
    elif st == 3 || st == 9
      # Guarding arms up in front of face
      pixel(bx + 2 * dir, ty, c_fist)
      pixel(bx + 2 * dir, ty + 1, c_skin)
    elif st != 7 || id != 6
      if id == 4
        # Traditional wide sumo open-palm guard stance!
        pixel(bx + 3 * dir, ty + 1 - bob, c_skin)
        pixel(bx + 3 * dir, ty - bob, c_fist)
        pixel(bx - 3 * dir, ty + 1 + bob, c_skin)
      else
        # Standard rhythmic fighting guard fists
        pixel(bx + 2 * dir, ty + 1 - bob, c_fist)
        pixel(bx - 2 * dir, ty + 1 + bob, c_skin)
      end
    end
  end

  def draw_projectiles(now, sx_off)
    var i = 0
    while i < 2
      if self.pact[i]
        var x = int(self.px[i]) + sx_off
        var y = int(self.py[i])
        var d = self.pvx[i] >= 0.0 ? 1 : -1
        var k = self.pkind[i]
        var fl = (now / 55) % 2

        if k == 0
          # HADOUKEN! Glowing cyan/white energy sphere + trailing flame
          rect_fill(x - 1, y - 1, 3, 3, 0x18B8FF)
          pixel(x, y, 0xFFFFFF)
          pixel(x + d, y, 0xB0FFFF)
          pixel(x - 2 * d, y - (fl == 0 ? 1 : 0), 0x0868E0)
          pixel(x - 2 * d, y + (fl == 0 ? 0 : 1), 0x0868E0)
          pixel(x - 3 * d, y, 0x0438A0)
        elif k == 1
          # SONIC BOOM! Spinning golden crescent blade
          var c_out = fl == 0 ? 0xFFEE20 : 0xFFA800
          line(x - 2, y, x + 2, y, 0xFFFFFF)
          pixel(x - 1, y - 1, c_out)
          pixel(x, y - 1, c_out)
          pixel(x + 1, y - 1, c_out)
          pixel(x - 1, y + 1, c_out)
          pixel(x, y + 1, c_out)
          pixel(x + 1, y + 1, c_out)
          pixel(x - 3 * d, y, 0xD07800)
        else
          # YOGA FIRE! Blazing flickering orange/red/yellow fireball
          rect_fill(x - 1, y - 1, 3, 3, fl == 0 ? 0xFF4800 : 0xFF7800)
          pixel(x, y, 0xFFFF80)
          pixel(x + d, y, 0xFFD020)
          pixel(x - 2 * d, y - fl, 0xC81800)
          pixel(x - 3 * d, y + fl - 1, 0x780C00)
        end
      end
      i += 1
    end
  end

  def draw_sparks(now, sx_off)
    var k = 0
    while k < 4
      if self.sact[k]
        var el = now - self.st[k]
        var x = self.sx[k] + sx_off
        var y = self.sy[k]
        var sk = self.skind[k]
        var r = el < 90 ? 1 : (el < 180 ? 2 : 3)

        if sk == 1
          # Block spark (crisp blue/white shield)
          var c = el < 100 ? 0xFFFFFF : 0x40C8FF
          line(x, y - r, x, y + r, c)
          if el < 110
            pixel(x - 1, y, 0x80E8FF)
            pixel(x + 1, y, 0x80E8FF)
          end
        elif sk == 2
          # Heavy / Clash starburst!
          if el < 110 pixel(x, y, 0xFFFFFF) end
          var c1 = el < 130 ? 0xFFEE30 : 0xFF5800
          var c2 = el < 130 ? 0xFF8800 : 0xC02000
          pixel(x - r, y, c1) pixel(x + r, y, c1)
          pixel(x, y - r, c1) pixel(x, y + r, c1)
          pixel(x - r, y - r, c2) pixel(x + r, y - r, c2)
          pixel(x - r, y + r, c2) pixel(x + r, y + r, c2)
        else
          # Standard orange-yellow hit spark
          if el < 90 pixel(x, y, 0xFFFFFF) end
          var c = el < 120 ? 0xFFD820 : 0xFF4810
          pixel(x - r, y - r, c) pixel(x + r, y - r, c)
          pixel(x - r, y + r, c) pixel(x + r, y + r, c)
        end
      end
      k += 1
    end
  end

  def draw_vs_intro(w, h, now)
    var el = now - self.phase_ms
    # Dramatic dark blue/red split arcade VS background
    rect_fill(0, 0, w / 2, h, 0x0C122C)
    rect_fill(w / 2, 0, w - w / 2, h, 0x260C12)
    # Subtle diagonal lightning divider behind VS
    var bolt_c = ((now / 70) % 2) == 0 ? 0x806818 : 0x602C0C
    line(w / 2 + 2, 0, w / 2 - 2, h - 1, bolt_c)

    # Slide-in fighters on far left & far right
    var slide = el < 350 ? (350 - el) * 8 / 350 : 0
    self.draw_fighter(0, 5 - slide, 14, 1, 0, self.phase_ms, now)
    self.draw_fighter(1, w - 6 + slide, 14, -1, 0, self.phase_ms, now)

    # P1 name top-left (rows 0-4), flashing VS center (rows 5-9), P2 name bottom-right (rows 11-15)
    font("small")
    var n1 = self.names[self.fid[0]]
    var n2 = self.names[self.fid[1]]
    text(10, 5, n1, self.accents[self.fid[0]])
    var w2 = text_ink_width(n2)
    text(w - 10 - w2, 16, n2, self.accents[self.fid[1]])

    # Center VS emblem with crisp dark backing
    var vsc = ((now / 120) % 2) == 0 ? 0xFFFFFF : 0xFFD820
    var vw = text_ink_width("VS")
    var vx0 = (w - vw) / 2
    rect_fill(vx0 - 1, 5, vw + 2, 6, 0x080810)
    text(vx0, 10, "VS", vsc)

    # Flash transition into arena
    if el > 2050
      clear(0x604010)
    end
  end

  def draw()
    var now = now_ms()
    self.step_sim(now)

    var w = width()
    var h = height()
    clear()

    if self.phase == 0
      self.draw_vs_intro(w, h, now)
      return
    end

    # KO strobe flash right on the finishing blow!
    var strobe_el = now - self.strobe_ms
    var sx_off = 0
    if now - self.shake_ms < 160
      sx_off = ((now / 40) % 2) == 0 ? 1 : -1
    end

    if strobe_el < 240 && ((strobe_el / 60) % 2) == 0
      clear(0x701010)
    else
      self.draw_stage(w, h, now, sx_off)
    end

    # Draw both fighters (orbit draw order during SPD spin; otherwise attacker in front!)
    var first = 0
    var second = 1
    if self.fst[0] == 13 || self.fst[1] == 13
      var grab_i = self.fst[0] == 13 ? 0 : 1
      var z_i = 1 - grab_i
      var sph = (now / 48) % 4
      if sph == 1
        # Grabbed opponent orbits in FRONT of Zangief
        first = z_i
        second = grab_i
      else
        # Zangief in front while opponent spins behind/beside
        first = grab_i
        second = z_i
      end
    elif self.fst[0] >= 5 && self.fst[0] <= 7 && !(self.fst[1] >= 5 && self.fst[1] <= 7)
      first = 1
      second = 0
    end
    self.draw_fighter(first, int(self.fx[first]) + sx_off, int(self.fy[first]), self.fdir[first], self.fst[first], self.fstm[first], now)
    self.draw_fighter(second, int(self.fx[second]) + sx_off, int(self.fy[second]), self.fdir[second], self.fst[second], self.fstm[second], now)

    self.draw_projectiles(now, sx_off)
    self.draw_sparks(now, sx_off)
    self.draw_hud(w, now)

    # Phase overlays: "ROUND X" -> "FIGHT!" and "K.O." / "<NAME> WINS"
    font("small")
    if self.phase == 1
      var el1 = now - self.phase_ms
      if el1 >= 80 && el1 < 620
        var ridx = self.round_num - 1
        if ridx < 0 ridx = 0 end
        if ridx > 2 ridx = 2 end
        var rlbl = self.rd_lbls[ridx]
        var rw = text_ink_width(rlbl)
        var rx0 = (w - rw) / 2
        rect_fill(rx0 - 1, 4, rw + 2, 7, 0x0C0C18)
        text(rx0, 10, rlbl, ridx == 2 ? 0xFF4030 : 0xFFFFFF)
      elif el1 >= 650 && el1 < 1180
        var fc = ((now / 90) % 2) == 0 ? 0xFFEE20 : 0xFF5810
        var fw = text_ink_width("FIGHT!")
        var fx0 = (w - fw) / 2
        rect_fill(fx0 - 1, 4, fw + 2, 7, 0x100808)
        text(fx0, 10, "FIGHT!", fc)
      end
    elif self.phase == 3 && self.winner >= 0
      var el3 = now - self.phase_ms
      if el3 >= 220 && el3 < 1250
        var kc = ((now / 100) % 2) == 0 ? 0xFFEE20 : 0xFF2818
        var kw = text_ink_width("K.O.!")
        var kx0 = (w - kw) / 2
        rect_fill(kx0 - 1, 4, kw + 2, 7, 0x180404)
        text(kx0, 10, "K.O.!", kc)
      elif el3 >= 1250
        var wl = self.win_lbls[self.fid[self.winner]]
        var ww = text_ink_width(wl)
        var wx0 = (w - ww) / 2
        rect_fill(wx0 - 1, 4, ww + 2, 7, 0x0C0C14)
        text(wx0, 10, wl, self.accents[self.fid[self.winner]])
      end
    end
  end
end

return StreetFighter()
