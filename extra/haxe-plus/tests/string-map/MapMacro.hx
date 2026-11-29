import haxe.macro.Context;
import haxe.macro.Expr;

class MapMacro {
	public static macro function info():Expr {
		var defines = Context.getDefines();
		var descending = true;
		var last:String = null;
		for (k in defines.keys()) {
			if (last != null && !(last > k))
				descending = false;
			last = k;
		}
		var probes = 0;
		for (pass in 0...50)
			for (name in ["haxe", "macro", "eval", "no-such-define", "target.name", "haxe_ver", "interp"])
				if (defines.exists(name))
					probes++;
		var table = new Map<String, Array<String>>();
		for (i in 0...300) {
			var k = "type" + (i % 37);
			var list = table.get(k);
			if (list == null) {
				list = [];
				table.set(k, list);
			}
			list.push("f" + i);
		}
		var copy = table.copy();
		copy.remove("type3");
		var lens = [for (k in table.keys()) table.get(k).length];
		var total = 0;
		for (n in lens)
			total += n;
		return macro $v{'macro $descending $probes ${defines.get("target.name")} ${lens.length} $total ${table.exists("type3")} ${copy.exists("type3")} ${[for (k in copy.keys()) k].length}'};
	}
}
