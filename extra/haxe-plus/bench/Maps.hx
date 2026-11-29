class Maps {
	static function key(i:Int):String {
		return "com.example.engine.scene.components.pkg" + (i % 13) + ".SomeLongTypeName" + i + ".method" + (i * 7);
	}

	static function main() {
		var n = 200000;
		var keys = [for (i in 0...n) key(i)];
		var t0 = Sys.time();
		var m = new Map<String, Int>();
		for (i in 0...n)
			if (!m.exists(keys[i]))
				m.set(keys[i], i);
		var t1 = Sys.time();
		var acc = 0;
		for (round in 0...10)
			for (i in 0...n) {
				var k = keys[(i * 7919 + round) % n];
				acc += m.get(k);
				if (m.exists(k + "?"))
					acc++;
			}
		var t2 = Sys.time();
		for (round in 0...3)
			for (i in 0...n)
				m.set(keys[i], i + round);
		var t3 = Sys.time();
		var count = 0;
		for (k in m.keys())
			count++;
		for (i in 0...1000)
			m.set(keys[i], -i);
		for (k in m.keys())
			count++;
		var t4 = Sys.time();
		Sys.println('build ${Std.int((t1 - t0) * 1000)} ms, lookups ${Std.int((t2 - t1) * 1000)} ms, replace ${Std.int((t3 - t2) * 1000)} ms, iterate ${Std.int((t4 - t3) * 1000)} ms, total ${Std.int((t4 - t0) * 1000)} ms, check $acc $count');
	}
}
