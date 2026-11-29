class Calls {
	static function fib(n:Int):Int {
		var a = n - 1;
		var b = n - 2;
		return n < 2 ? n : fib(a) + fib(b);
	}

	static function make(i:Int) {
		return {x: i, y: i + 1, name: "p"};
	}

	static function main() {
		var t0 = Sys.time();
		var r = fib(32);
		var t1 = Sys.time();
		var s = 0;
		for (i in 0...3000000)
			s += make(i).y;
		var t2 = Sys.time();
		Sys.println('calls ${Std.int((t1 - t0) * 1000)} ms, objects ${Std.int((t2 - t1) * 1000)} ms, check $r $s');
	}
}
