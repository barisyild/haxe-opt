import haxe.ds.StringMap;
import sys.thread.Lock;
import sys.thread.Mutex;
import sys.thread.Thread;

class Main {
	static var seed = 20261129;

	static function rnd(n:Int):Int {
		seed = (seed * 1103515245 + 12345) & 0x7fffffff;
		return (seed >> 8) % n;
	}

	static function key(i:Int):String {
		return "com.example.pkg" + (i % 7) + ".Type" + i;
	}

	static function sum(s:String):Int {
		var h = 7;
		for (i in 0...s.length)
			h = (h * 31 + s.charCodeAt(i)) & 0xffffff;
		return h;
	}

	static function order(m:Map<String, Int>):String {
		var b = new StringBuf();
		for (k in m.keys()) {
			b.add(k);
			b.add(",");
		}
		b.add("|");
		for (v in m) {
			b.add(v);
			b.add(",");
		}
		b.add("|");
		for (k => v in m) {
			b.add(k);
			b.add("=");
			b.add(v);
			b.add(",");
		}
		return b.toString();
	}

	static function small() {
		var m = new Map<String, Int>();
		Sys.println('empty [${order(m)}] ${m.toString()} ${m.exists("a")} ${m.get("a")} ${m.remove("a")}');
		for (n in [1, 2, 7, 8, 9, 15, 16, 17, 33, 100]) {
			var m = new Map<String, Int>();
			for (i in 0...n)
				m.set(key(i * 3), i);
			var acc = 0;
			for (round in 0...6)
				for (i in 0...n * 3 + 2) {
					if (m.exists(key(i)))
						acc += m.get(key(i)) + 1;
					else
						acc -= 1;
					if (m.get(key(i)) == null)
						acc -= 2;
				}
			Sys.println('small $n $acc ${sum(order(m))} ${sum(m.toString())}');
		}
		var m = ["b" => 2, "a" => 1, "c" => 3, "aa" => 4, "B" => 5, "" => 6];
		Sys.println(order(m));
		Sys.println(m.toString());
		for (i in 0...40)
			m.exists("zz");
		m.set("zz", 7);
		Sys.println('${m.exists("zz")} ${m.get("zz")} ${m.remove("zz")} ${m.exists("zz")} ${m.get("zz")} ${m.remove("zz")}');
		Sys.println(order(m));
	}

	static function check(tag:String, m:Map<String, Int>, model:Array<Null<Int>>):Int {
		var bad = 0, live = 0;
		for (i in 0...model.length) {
			var k = key(i);
			var v = model[i];
			if (m.get(k) != v)
				bad++;
			if (m.exists(k) != (v != null))
				bad++;
			if (v != null)
				live++;
		}
		var seen = 0;
		var last:String = null;
		for (k in m.keys()) {
			seen++;
			if (last != null && !(last > k))
				bad++;
			last = k;
		}
		if (seen != live)
			bad++;
		if (bad != 0)
			Sys.println('MISMATCH $tag $bad');
		return live;
	}

	static function churn(universe:Int, ops:Int) {
		var m = new Map<String, Int>();
		var model:Array<Null<Int>> = [for (i in 0...universe) null];
		var acc = 0;
		for (op in 0...ops) {
			var i = rnd(universe);
			var k = key(i);
			switch (rnd(16)) {
				case 0 | 1 | 2 | 3:
					m.set(k, op);
					model[i] = op;
				case 4 | 5:
					if (m.remove(k) != (model[i] != null))
						acc += 1000003;
					model[i] = null;
				case 6:
					if (rnd(40) == 0) {
						var c = m.copy();
						c.set(k, -1);
						c.remove(key((i + 1) % universe));
						if (c.get(k) != -1)
							acc += 7;
						acc = (acc + check("copy", m, model)) & 0xffffff;
					}
				case 7:
					if (rnd(500) == 0) {
						m.clear();
						for (j in 0...universe)
							model[j] = null;
					}
				default:
					var v = m.get(k);
					if (v != model[i])
						acc += 1000033;
					if (m.exists(k) != (v != null))
						acc += 1000037;
					acc = (acc * 31 + (v == null ? 1 : v)) & 0xffffff;
			}
			if (op % 5000 == 4999)
				acc = (acc * 31 + sum(order(m)) + check("churn", m, model)) & 0xffffff;
		}
		Sys.println('churn $universe $ops $acc ${check("end", m, model)} ${sum(m.toString())}');
	}

	static function grow(n:Int) {
		var m = new Map<String, Int>();
		var model:Array<Null<Int>> = [for (i in 0...n) null];
		var acc = 0;
		for (i in 0...n) {
			var j = (i * 7919) % n;
			var k = key(j);
			if (!m.exists(k)) {
				if (m.get(k) != null)
					acc++;
				m.set(k, i);
				model[j] = i;
			}
			var p = key(rnd(n));
			acc = (acc * 31 + (m.exists(p) ? m.get(p) : -1)) & 0xffffff;
			if (i % 4096 == 4095)
				acc = (acc + check("grow", m, model)) & 0xffffff;
		}
		acc = (acc * 31 + sum(order(m))) & 0xffffff;
		for (i in 0...n)
			if (i % 2 == 0) {
				if (!m.remove(key(i)))
					acc++;
				model[i] = null;
			}
		acc = (acc + check("halved", m, model)) & 0xffffff;
		for (i in 0...n)
			if (i % 4 == 0) {
				m.set(key(i), -i);
				model[i] = -i;
			}
		acc = (acc * 31 + check("regrown", m, model) + sum(order(m))) & 0xffffff;
		Sys.println('grow $n $acc');
	}

	static function interleaved() {
		var m = new Map<String, Int>();
		var acc = 0;
		for (i in 0...4000) {
			m.set(key(i % 900), i);
			if (i % 3 == 0)
				m.remove(key((i * 7) % 900));
			if (i % 10 == 9) {
				var c = 0;
				var last:String = null;
				for (k in m.keys()) {
					if (last != null && !(last > k))
						acc += 1000003;
					last = k;
					c = (c * 31 + m.get(k)) & 0xffffff;
				}
				acc = (acc * 31 + c) & 0xffffff;
			}
			if (i % 1000 == 999) {
				var c = m.copy();
				for (j in 0...50)
					c.remove(key(j));
				acc = (acc * 31 + sum(order(c)) + sum(c.toString())) & 0xffffff;
			}
		}
		var big = new Map<String, Int>();
		for (i in 0...3000)
			big.set(key(i), i);
		for (i in 0...3000)
			if (!big.exists(key(i)))
				acc++;
		var first = sum(order(big));
		for (round in 0...4)
			for (i in 0...3000)
				big.set(key((i * 13) % 3000), round * 10000 + i);
		var second = sum(order(big));
		for (i in 0...3000)
			if (i % 5 != 0)
				big.remove(key(i));
		var third = sum(order(big));
		big.set(key(1), -1);
		big.remove(key(5));
		Sys.println('interleaved $acc $first $second $third ${sum(order(big))} ${sum(big.toString())}');
	}

	static function special() {
		var long = [for (i in 0...300) "segment"].join("/");
		var keys = [
			"", " ", "a", "A", "a ", "\x00", "a\x00b", "a\x00c", "ğüşıöç", "ğüşıöÇ", "😀", "😀😀", "日本語", "0", "00", "-1", "null", "true", long, long + "a",
			long + "b", long.substr(1)
		];
		var m = new Map<String, Int>();
		for (round in 0...3) {
			for (i in 0...keys.length)
				if ((i + round) % 3 != 0)
					m.set(keys[i], i * 10 + round);
				else
					m.remove(keys[i]);
			var b = new StringBuf();
			for (pass in 0...20)
				for (i in 0...keys.length) {
					b.add(m.exists(keys[i]) ? "1" : "0");
					var v = m.get(keys[i]);
					b.add(v == null ? "n" : Std.string(v));
				}
			var lens = [for (k in m.keys()) k.length];
			Sys.println('special $round ${sum(b.toString())} $lens ${sum(m.toString())}');
		}
		var built = new Map<String, String>();
		for (i in 0...200)
			built.set("k" + i, "v" + i);
		var hits = 0;
		for (pass in 0...5)
			for (i in 0...400) {
				var k = "k" + i;
				if (built.exists(k) && built.get(k) == "v" + i)
					hits++;
				if (built.get(k + "") == null)
					hits += 1000;
			}
		Sys.println('built $hits');
	}

	static function longKeys() {
		var huge = [for (i in 0...700) "abcdefgh"].join("");
		var other = huge.substr(0, 5000) + "x" + huge.substr(5001);
		var m = new Map<String, Int>();
		for (i in 0...300)
			m.set(key(i), i);
		var acc = 0;
		for (pass in 0...3)
			for (i in 0...400)
				if (m.exists(key(i)))
					acc += m.get(key(i));
		Sys.println('long before ${m.exists(huge)} ${m.get(huge)} ${m.remove(huge)} $acc');
		m.set(huge, -7);
		m.set(key(1000), 1000);
		Sys.println('long set ${m.exists(huge)} ${m.get(huge)} ${m.exists(other)} ${m.get(other)} ${m.get(key(1000))} ${m.get(key(5))}');
		m.set(other, -8);
		for (i in 0...300)
			if (i % 3 == 0)
				m.remove(key(i));
		var lens = 0;
		var count = 0;
		var last:String = null;
		var sorted = true;
		for (k in m.keys()) {
			lens += k.length;
			count++;
			if (last != null && !(last > k))
				sorted = false;
			last = k;
		}
		Sys.println('long order $count $lens $sorted ${m.get(huge)} ${m.get(other)} ${m.remove(huge)} ${m.exists(huge)} ${m.exists(other)}');
		for (pass in 0...3)
			for (i in 0...400)
				if (m.exists(key(i)))
					acc += m.get(key(i));
		m.clear();
		for (i in 0...100)
			m.set(key(i), -i);
		for (pass in 0...3)
			for (i in 0...150)
				if (m.exists(key(i)))
					acc += m.get(key(i));
		var first = new Map<String, Int>();
		first.set(huge, 1);
		for (i in 0...200) {
			first.set(key(i), i);
			if (first.exists(key(i * 2)))
				acc++;
		}
		Sys.println('long after $acc ${sum(order(m))} ${first.get(huge)} ${first.exists(other)} ${[for (k in first.keys()) k].length}');
	}

	static function iterating() {
		var m = new Map<String, Int>();
		for (i in 0...50)
			m.set(key(i), i);
		for (i in 0...100)
			m.exists(key(i));
		var steps = 0;
		for (k in m.keys()) {
			m.remove(k);
			m.set(k + "x", steps++);
			if (steps % 7 == 0)
				m.set(key(steps * 100), -steps);
		}
		Sys.println('iterating $steps ${sum(order(m))}');
		var it = m.iterator();
		m.clear();
		var left = 0;
		while (it.hasNext()) {
			it.next();
			left++;
		}
		Sys.println('snapshot $left ${order(m)}');
		var kv = m.keyValueIterator();
		m.set("late", 1);
		Sys.println('late ${kv.hasNext()} ${[for (k => v in m) k + v]}');
	}

	static function copies() {
		var a = new Map<String, Int>();
		for (i in 0...500)
			a.set(key(i), i);
		for (pass in 0...3)
			for (i in 0...700)
				a.exists(key(i));
		var b = a.copy();
		for (i in 0...700)
			b.exists(key(i));
		for (i in 0...500) {
			if (i % 3 == 0)
				a.remove(key(i));
			if (i % 5 == 0)
				b.set(key(i), -i);
			if (i % 7 == 0)
				b.set(key(i + 1000), i);
		}
		var sa = 0, sb = 0;
		for (i in 0...1700) {
			var k = key(i);
			sa = (sa * 31 + (a.exists(k) ? a.get(k) + 1 : 0)) & 0xffffff;
			sb = (sb * 31 + (b.exists(k) ? b.get(k) + 1 : 0)) & 0xffffff;
		}
		var c = b.copy();
		b.clear();
		Sys.println('copies $sa $sb ${sum(order(a))} ${sum(order(c))} [${order(b)}] ${c.exists(key(5))} ${b.exists(key(5))}');
	}

	static function threads() {
		var m = new Map<String, Int>();
		var mutex = new Mutex();
		var done = new Lock();
		var workers = 4, per = 600;
		for (w in 0...workers)
			Thread.create(function() {
				for (i in 0...per) {
					var k = key(i * workers + w);
					mutex.acquire();
					if (!m.exists(k))
						m.set(k, w);
					var other = key(i * workers + (w + 1) % workers);
					if (m.exists(other) && i % 9 == 0)
						m.remove(other);
					mutex.release();
				}
				done.release();
			});
		for (w in 0...workers)
			done.wait();
		var present = 0, total = 0;
		for (i in 0...workers * per) {
			if (m.exists(key(i))) {
				present++;
				total += m.get(key(i));
			}
		}
		var descending = true;
		var last:String = null;
		var count = 0;
		for (k in m.keys()) {
			if (last != null && !(last > k))
				descending = false;
			last = k;
			count++;
		}
		Sys.println('threads ${present == count} $descending ${count > 0} ${total >= 0}');
		var turn = new Mutex();
		var shared = new Map<String, Int>();
		var finished = new Lock();
		var t = Thread.create(function() {
			for (i in 0...300) {
				turn.acquire();
				shared.set("w" + i, i);
				shared.remove("m" + i);
				turn.release();
			}
			finished.release();
		});
		for (i in 0...300) {
			turn.acquire();
			shared.set("m" + (i + 150), i);
			shared.exists("w" + i);
			turn.release();
		}
		finished.wait();
		var ws = 0, ms = 0;
		for (i in 0...450) {
			if (shared.exists("w" + i))
				ws++;
			if (shared.exists("m" + i))
				ms++;
		}
		Sys.println('turns $ws ${ms >= 150 && ms <= 300}');
	}

	static function main() {
		small();
		churn(40, 30000);
		churn(700, 40000);
		churn(5000, 40000);
		grow(20000);
		interleaved();
		special();
		longKeys();
		iterating();
		copies();
		threads();
		Sys.println(MapMacro.info());
		var env = Sys.environment();
		var descending = true;
		var last:String = null;
		for (k in env.keys()) {
			if (last != null && !(last > k))
				descending = false;
			last = k;
		}
		Sys.println('environment ${env.exists("PATH")} ${env.get("PATH") == Sys.getEnv("PATH")} $descending ${env.exists("HAXE_PLUS_NO_SUCH_VARIABLE")}');
	}
}
