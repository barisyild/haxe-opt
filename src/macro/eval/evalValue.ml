(*
	The Haxe Compiler
	Copyright (C) 2005-2019  Haxe Foundation

	This program is free software; you can redistribute it and/or
	modify it under the terms of the GNU General Public License
	as published by the Free Software Foundation; either version 2
	of the License, or (at your option) any later version.

	This program is distributed in the hope that it will be useful,
	but WITHOUT ANY WARRANTY; without even the implied warranty of
	MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
	GNU General Public License for more details.

	You should have received a copy of the GNU General Public License
	along with this program; if not, write to the Free Software
	Foundation, Inc., 51 Franklin Street, Fifth Floor, Boston, MA  02110-1301, USA.
 *)
open Extlib_leftovers
open Globals

type cmp =
	| CEq
	| CSup
	| CInf
	| CUndef

type vstring = {
	(* The bytes representation of the string. This is only evaluated if we
	   need it for something like random access. *)
	sstring : UTF8.t;
	(* The length of the string. *)
	slength : int;
	(* The current (character * byte) offsets. *)
	mutable soffsets : (int ref * int ref) list;
}

type vstring_buffer = {
	        bbuffer : Buffer.t;
	mutable blength : int;
}

let vstring_equal s1 s2 =
	s1 == s2 || s1.sstring = s2.sstring

module RuntimeStringHashtbl = struct
	type 'value bucket =
		| Nil
		| Cons of int * string * (vstring * 'value) * 'value bucket

	type 'value t = {
		mutable tree : (vstring * 'value) StringMap.t;
		mutable table : 'value bucket array;
		mutable size : int;
		mutable pending : string list;
		mutable npending : int;
		mutable version : int;
		mutable count : int;
		mutable limit : int;
	}

	let first_limit = 32
	let min_entries = 8
	let min_size = 16
	let max_size = 1 lsl 24
	let min_pending = 16
	let max_key = 4096

	let rec size_for n size =
		if size >= 2 * n || size >= max_size then size else size_for n (size * 2)

	let rec chain_find h (s : string) chain = match chain with
		| Nil -> raise Not_found
		| Cons (h',k,d,next) -> if h' == h && (k == s || String.equal k s) then d else chain_find h s next

	let rec chain_mem h (s : string) chain = match chain with
		| Nil -> false
		| Cons (h',k,_,next) -> (h' == h && (k == s || String.equal k s)) || chain_mem h s next

	let rec chain_remove h (s : string) chain = match chain with
		| Nil -> Nil
		| Cons (h',k,d,next) -> if h' == h && (k == s || String.equal k s) then next else Cons (h',k,d,chain_remove h s next)

	let rec chain_move table mask chain = match chain with
		| Nil -> ()
		| Cons (h,k,d,next) ->
			let i = h land mask in
			Array.unsafe_set table i (Cons (h,k,d,Array.unsafe_get table i));
			chain_move table mask next

	let rec chain_add tree chain = match chain with
		| Nil -> tree
		| Cons (_,k,d,next) -> chain_add (StringMap.add k d tree) next

	let[@poll error] commit_tree this version tree =
		if this.version == version then begin
			this.tree <- tree;
			this.version <- version + 1;
			true
		end else
			false

	let[@poll error] commit_table this version table size =
		if this.version == version then begin
			this.table <- table;
			this.size <- size;
			this.version <- version + 1;
			true
		end else
			false

	let[@poll error] commit_slot this version table i chain size tree pending npending =
		if this.version == version then begin
			Array.unsafe_set table i chain;
			this.size <- size;
			this.tree <- tree;
			this.pending <- pending;
			this.npending <- npending;
			this.version <- version + 1;
			true
		end else
			false

	let[@poll error] commit_sync this version tree =
		if this.version == version then begin
			this.tree <- tree;
			this.pending <- [];
			this.npending <- 0;
			this.version <- version + 1;
			true
		end else
			false

	let[@poll error] commit_demote this version =
		if this.version == version then begin
			this.table <- [||];
			this.size <- 0;
			this.limit <- max_int;
			this.version <- version + 1;
			true
		end else
			false

	let promote this =
		let version = this.version in
		let table = this.table in
		let tree = this.tree in
		let count = this.count in
		if Array.length table = 0 then begin
			let n = StringMap.cardinal tree in
			if n < min_entries then begin
				this.count <- 0;
				if this.limit < max_size then this.limit <- this.limit * 2
			end else if count < n / 4 then
				this.limit <- (if 2 * count > n / 4 then 2 * count else n / 4)
			else if StringMap.exists (fun k _ -> String.length k > max_key) tree then
				this.limit <- max_int
			else begin
				let size = size_for n min_size in
				let table = Array.make size Nil in
				StringMap.iter (fun k d ->
					let h = Hashtbl.hash k in
					let i = h land (size - 1) in
					Array.unsafe_set table i (Cons (h,k,d,Array.unsafe_get table i))
				) tree;
				ignore (commit_table this version table n)
			end
		end

	let grow this =
		let version = this.version in
		let table = this.table in
		let size = this.size in
		let n = Array.length table in
		if n > 0 && n < max_size && size > 2 * n then begin
			let n' = if n * 4 > max_size then max_size else n * 4 in
			let table' = Array.make n' Nil in
			for i = 0 to n - 1 do
				chain_move table' (n' - 1) (Array.unsafe_get table i)
			done;
			ignore (commit_table this version table' size)
		end

	let rec sync this =
		let version = this.version in
		let table = this.table in
		let tree = this.tree in
		let pending = this.pending in
		let npending = this.npending in
		let n = Array.length table in
		if n = 0 || npending = 0 then
			tree
		else begin
			let tree' = if npending < 0 then begin
				let acc = ref StringMap.empty in
				for i = 0 to n - 1 do
					acc := chain_add !acc (Array.unsafe_get table i)
				done;
				!acc
			end else
				List.fold_left (fun acc s ->
					let h = Hashtbl.hash s in
					match chain_find h s (Array.unsafe_get table (h land (n - 1))) with
					| d -> StringMap.add s d acc
					| exception Not_found -> StringMap.remove s acc
				) tree pending
			in
			if commit_sync this version tree' then tree' else sync this
		end

	let rec demote this =
		let version = this.version in
		let table = this.table in
		let npending = this.npending in
		if Array.length table > 0 then begin
			if npending <> 0 then begin
				ignore (sync this);
				demote this
			end else if not (commit_demote this version) then
				demote this
		end

	let rec add this key v =
		let version = this.version in
		let table = this.table in
		let tree = this.tree in
		let size = this.size in
		let pending = this.pending in
		let npending = this.npending in
		let s = key.sstring in
		let d = (key,v) in
		let n = Array.length table in
		if n = 0 then begin
			if commit_tree this version (StringMap.add s d tree) then begin
				let c = this.count + 1 in
				this.count <- c;
				if c >= this.limit then promote this
			end else
				add this key v
		end else if String.length s > max_key then begin
			demote this;
			add this key v
		end else begin
			let h = Hashtbl.hash s in
			let i = h land (n - 1) in
			let chain = Array.unsafe_get table i in
			let existed = chain_mem h s chain in
			let chain' = Cons (h,s,d,if existed then chain_remove h s chain else chain) in
			let size' = if existed then size else size + 1 in
			let committed =
				if npending < 0 then
					commit_slot this version table i chain' size' tree pending npending
				else if npending >= min_pending && npending >= size' then
					commit_slot this version table i chain' size' StringMap.empty [] (-1)
				else
					commit_slot this version table i chain' size' tree (s :: pending) (npending + 1)
			in
			if committed then begin
				if size' > 2 * n then grow this
			end else
				add this key v
		end

	let copy this = {
		tree = sync this;
		table = [||];
		size = 0;
		pending = [];
		npending = 0;
		version = 0;
		count = 0;
		limit = first_limit;
	}

	let create () = {
		tree = StringMap.empty;
		table = [||];
		size = 0;
		pending = [];
		npending = 0;
		version = 0;
		count = 0;
		limit = first_limit;
	}

	let find this key =
		let table = this.table in
		let tree = this.tree in
		let s = key.sstring in
		let n = Array.length table in
		if n = 0 then begin
			let c = this.count + 1 in
			this.count <- c;
			if c >= this.limit then promote this;
			StringMap.find s tree
		end else if String.length s > max_key then
			raise Not_found
		else begin
			let h = Hashtbl.hash s in
			chain_find h s (Array.unsafe_get table (h land (n - 1)))
		end

	let fold f this acc = StringMap.fold f (sync this) acc

	let is_empty this =
		let table = this.table in
		let tree = this.tree in
		let size = this.size in
		if Array.length table = 0 then StringMap.is_empty tree else size = 0

	let iter f this = StringMap.iter f (sync this)

	let mem this key =
		let table = this.table in
		let tree = this.tree in
		let s = key.sstring in
		let n = Array.length table in
		if n = 0 then begin
			let c = this.count + 1 in
			this.count <- c;
			if c >= this.limit then promote this;
			StringMap.mem s tree
		end else if String.length s > max_key then
			false
		else begin
			let h = Hashtbl.hash s in
			chain_mem h s (Array.unsafe_get table (h land (n - 1)))
		end

	let rec remove this key =
		let version = this.version in
		let table = this.table in
		let tree = this.tree in
		let size = this.size in
		let pending = this.pending in
		let npending = this.npending in
		let s = key.sstring in
		let n = Array.length table in
		if n = 0 then begin
			let tree' = StringMap.remove s tree in
			if tree' != tree && not (commit_tree this version tree') then remove this key
		end else if String.length s <= max_key then begin
			let h = Hashtbl.hash s in
			let i = h land (n - 1) in
			let chain = Array.unsafe_get table i in
			if chain_mem h s chain then begin
				let chain' = chain_remove h s chain in
				let committed =
					if npending < 0 then
						commit_slot this version table i chain' (size - 1) tree pending npending
					else if npending >= min_pending && npending >= size then
						commit_slot this version table i chain' (size - 1) StringMap.empty [] (-1)
					else
						commit_slot this version table i chain' (size - 1) tree (s :: pending) (npending + 1)
				in
				if not committed then remove this key
			end
		end

	let[@poll error] clear this =
		this.tree <- StringMap.empty;
		this.table <- [||];
		this.size <- 0;
		this.pending <- [];
		this.npending <- 0;
		this.count <- 0;
		this.limit <- first_limit;
		this.version <- this.version + 1
end

module RuntimeIntHashtbl = struct
	type 'value t = 'value IntHashtbl.t

	let add this key v = IntHashtbl.replace this key v
	let copy this = IntHashtbl.copy this
	let create () = IntHashtbl.create 0
	let find this key = IntHashtbl.find this key
	let fold f this acc = IntHashtbl.fold f this acc
	let is_empty this = IntHashtbl.length this = 0
	let iter f this = IntHashtbl.iter f this
	let mem this key = IntHashtbl.mem this key
	let remove this key = IntHashtbl.remove this key
	let clear this = IntHashtbl.clear this
end

type vregex = {
	r : Pcre2.regexp;
	r_rex_string : vstring;
	r_global : bool;
	mutable r_string : string;
	mutable r_groups : Pcre2.substrings array;
}

type vzlib = {
	z : Extc.zstream;
	mutable z_flush : Extc.zflush;
}

type vprototype_kind =
	| PClass of int list
	| PEnum of (string * int list) list
	| PInstance
	| PObject

type vhandle =
	| HLoop of Luv.Loop.t
	| HIdle of Luv.Idle.t
	| HTimer of Luv.Timer.t
	| HAsync of Luv.Async.t
	| HBuffer of Luv.Buffer.t
	| HSockAddr of Luv.Sockaddr.t
	| HTcp of Luv.TCP.t
	| HUdp of Luv.UDP.t
	| HPipe of Luv.Pipe.t
	| HTty of Luv.TTY.t
	| HFile of Luv.File.t
	| HDir of Luv.File.Dir.t
	| HSignal of Luv.Signal.t
	| HProcess of Luv.Process.t
	| HRedirection of Luv.Process.redirection
	| HAddrRequest of Luv.DNS.Addr_info.Request.t
	| HNameRequest of Luv.DNS.Name_info.Request.t
	| HFileRequest of Luv.File.Request.t
	| HRandomRequest of Luv.Random.Request.t
	| HThreadPoolRequest of Luv.Thread_pool.Request.t
	| HFileModeNumeric of Luv.File.Mode.numeric
	| HFsEvent of Luv.FS_event.t
	| HThread of Luv.Thread.t
	| HOnce of Luv.Once.t
	| HMutex of Luv.Mutex.t
	| HRwLock of Luv.Rwlock.t
	| HSemaphore of Luv.Semaphore.t
	| HCondition of Luv.Condition.t
	| HBarrier of Luv.Barrier.t
	| HFsPoll of Luv.FS_poll.t
	| HPrepare of Luv.Prepare.t
	| HCheck of Luv.Check.t

type value =
	| VNull
	| VTrue
	| VFalse
	| VInt32 of int32
	| VFloat of float
	| VEnumValue of venum_value
	| VObject of vobject
	| VInstance of vinstance
	| VString of vstring
	| VArray of varray
	| VVector of vvector
	| VPrototype of vprototype
	| VFunction of vfunc * bool
	| VFieldClosure of value * vfunc
	| VLazy of value Lazy.t
	| VNativeString of string
	| VHandle of vhandle
	| VInt64 of Signed.Int64.t
	| VUInt64 of Unsigned.UInt64.t

and vfunc = value list -> value

and vobject = {
	(* The fields of the object known when it is created. *)
	mutable ofields : value array;
	(* The prototype of the object. *)
	mutable oproto : vobject_proto;
}

and vobject_proto =
	| OProto of vprototype
	| ODictionary of value IntMap.t

and vprototype = {
	(* The path of the prototype. Using rev_hash on this gives the original dot path. *)
	ppath : int;
	(* The fields of the prototype itself (static fields). *)
	pfields : value array;
	(* Map from hashed name to field offset (in pfields). *)
	pnames : int IntMap.t;
	(* The fields of instances of this prototype (non-static fields). *)
	pinstance_fields : value array;
	(* Map from hashed name to field offset (in pinstance_fields). *)
	pinstance_names : int IntMap.t;
	(*
		The parent prototype in case of inheritance. Static inheritance is reflected here
		as well because that information is requires for Type.getSuperClass.
	*)
	pparent : vprototype option;
	(* The [vprototype_kind]. *)
	pkind : vprototype_kind;
	(* The value of this prototype, i.e. VPrototype self. *)
	mutable pvalue : value;
}

and vinstance_kind =
	| IBytes of bytes
	| IRegex of vregex
	| IDate of float
	| IStringMap of value RuntimeStringHashtbl.t
	| IIntMap of value RuntimeIntHashtbl.t
	| IObjectMap of (value,value) Hashtbl.t
	| IOutput of Buffer.t (* BytesBuffer *)
	| IBuffer of vstring_buffer(* StringBuf *)
	| IPos of pos
	| IUtf8 of UTF8.Buf.buf
	| IProcess of Process.process
	| IInChannel of in_channel * bool ref (* FileInput *)
	| IOutChannel of out_channel (* FileOutput *)
	| ISocket of Unix.file_descr
	| IThread of vthread
	| IMutex of vmutex
	| ILock of vlock
	| ITls of int
	| IDeque of vdeque
	| IZip of vzlib (* Compress/Uncompress *)
	| ITypeDecl of Type.module_type
	| ILazyType of (Type.tlazy ref) * (unit -> value)
	| IRef of Obj.t
	(* SSL *)
	| IMbedtlsConfig of Mbedtls.mbedtls_ssl_config
	| IMbedtlsCtrDrbg of Mbedtls.mbedtls_ctr_drbg_context
	| IMbedtlsEntropy of Mbedtls.mbedtls_entropy_context
	| IMbedtlsPkContext of Mbedtls.mbedtls_pk_context
	| IMbedtlsSsl of Mbedtls.mbedtls_ssl_context
	| IMbedtlsX509Crt of Mbedtls.mbedtls_x509_crt
	| INormal
	| IAtomicBool of bool Atomic.t
	| IAtomicInt of int Atomic.t
	| IAtomicObject of value Atomic.t

and vinstance = {
	(* The fields of this instance. *)
	ifields : value array;
	(*
		The prototype of this instance. Field offsets for ifields can be found using
		iproto.pinstance_names.
	*)
	iproto : vprototype;
	(* The [vinstance_kind]. *)
	mutable ikind : vinstance_kind;
}

and varray = {
	mutable avalues : value array;
	mutable alength : int
}

and vvector = value array

and venum_value = {
	eindex : int;
	eargs : value array;
	epath : int;
	mutable enpos : pos option;
}

and vthread = {
	mutable tthread : Thread.t;
	tdeque : vdeque;
	mutable tevents : value;
	mutable tstorage : value IntMap.t;
}

and vdeque = {
	mutable dvalues : value list;
	dmutex : Mutex.t;
}

and vmutex = {
	mmutex : Mutex.t;
	mutable mowner : (int * int) option; (* thread ID * same thread lock count *)
}

and vlock = {
	ldeque : vdeque;
}

let same_handle h1 h2 =
	match h1, h2 with
	| HLoop h1, HLoop h2 -> h1 == h2
	| HIdle h1, HIdle h2 -> h1 == h2
	| HTimer h1, HTimer h2 -> h1 == h2
	| HAsync h1, HAsync h2 -> h1 == h2
	| HBuffer h1, HBuffer h2 -> h1 == h2
	| HSockAddr h1, HSockAddr h2 -> h1 == h2
	| HTcp h1, HTcp h2 -> h1 == h2
	| HPipe h1, HPipe h2 -> h1 == h2
	| HTty h1, HTty h2 -> h1 == h2
	| HFile h1, HFile h2 -> h1 == h2
	| HDir h1, HDir h2 -> h1 == h2
	| HUdp h1, HUdp h2 -> h1 == h2
	| HSignal h1, HSignal h2 -> h1 == h2
	| HProcess h1, HProcess h2 -> h1 == h2
	| HRedirection h1, HRedirection h2 -> h1 == h2
	| HFileRequest h1, HFileRequest h2 -> h1 == h2
	| HNameRequest h1, HNameRequest h2 -> h1 == h2
	| HAddrRequest h1, HAddrRequest h2 -> h1 == h2
	| HRandomRequest h1, HRandomRequest h2 -> h1 == h2
	| HThreadPoolRequest h1, HThreadPoolRequest h2 -> h1 == h2
	| HFileModeNumeric h1, HFileModeNumeric h2 -> h1 == h2
	| HFsEvent h1, HFsEvent h2 -> h1 == h2
	| HThread h1, HThread h2 -> Luv.Thread.equal h1 h2
	| HOnce h1, HOnce h2 -> h1 == h2
	| HMutex h1, HMutex h2 -> h1 == h2
	| HRwLock h1, HRwLock h2 -> h1 == h2
	| HSemaphore h1, HSemaphore h2 -> h1 == h2
	| HCondition h1, HCondition h2 -> h1 == h2
	| HBarrier h1, HBarrier h2 -> h1 == h2
	| HFsPoll h1, HFsPoll h2 -> h1 == h2
	| HPrepare h1, HPrepare h2 -> h1 == h2
	| HCheck h1, HCheck h2 -> h1 == h2
	| HBuffer _,_ | HAsync _,_ | HTimer _, _ | HLoop _, _ | HIdle _, _ | HSockAddr _, _
	| HTcp _, _ | HPipe _, _ | HTty _, _ | HFile _, _ | HUdp _, _ | HSignal _, _
	| HProcess _, _ | HRedirection _, _| HFileRequest _, _ | HAddrRequest _, _
	| HNameRequest _, _ | HRandomRequest _, _ | HThreadPoolRequest _, _
	| HFileModeNumeric _, _ | HDir _, _ | HFsEvent _, _ | HThread _, _ | HOnce _, _
	| HMutex _, _ | HRwLock _, _ | HSemaphore _, _ | HCondition _, _ | HBarrier _, _
	| HFsPoll _, _ | HPrepare _, _ | HCheck _, _ -> false

let rec equals a b = match a,b with
	| VTrue,VTrue
	| VFalse,VFalse
	| VNull,VNull -> true
	| VInt32 a,VInt32 b -> a = b
	| VFloat a,VFloat b -> a = b
	| VFloat a,VInt32 b -> a = (Int32.to_float b)
	| VInt32 a,VFloat b -> (Int32.to_float a) = b
	| VEnumValue a,VEnumValue b -> a == b || a.eindex = b.eindex && Array.length a.eargs = 0 && Array.length b.eargs = 0 && a.epath = b.epath
	| VObject vo1,VObject vo2 -> vo1 == vo2
	| VInstance vi1,VInstance vi2 -> vi1 == vi2
	| VString s1,VString s2 -> vstring_equal s1 s2
	| VArray va1,VArray va2 -> va1 == va2
	| VVector vv1,VVector vv2 -> vv1 == vv2
	| VFunction(vf1,_),VFunction(vf2,_) -> vf1 == vf2
	| VPrototype proto1,VPrototype proto2 -> proto1.ppath = proto2.ppath
	| VFieldClosure(v1,f1),VFieldClosure(v2,f2) -> f1 == f2 && equals v1 v2
	| VNativeString s1,VNativeString s2 -> s1 = s2
	| VHandle h1,VHandle h2 -> same_handle h1 h2
	| VLazy f1,_ -> equals (Lazy.force f1) b
	| _,VLazy f2 -> equals a (Lazy.force f2)
	| _ -> a == b

module ValueHashtbl = Hashtbl.Make(struct
	type t = value

	let equal = equals

	let hash _ = 0
end)

let vnull = VNull
let vtrue = VTrue
let vfalse = VFalse

(* A fresh array of [n] nulls. Array literals are allocated inline, without the C call Array.make
   is; they are never shared, arrays being mutable. *)
let make_fields n = match n with
	| 0 -> [||]
	| 1 -> [|vnull|]
	| 2 -> [|vnull;vnull|]
	| 3 -> [|vnull;vnull;vnull|]
	| 4 -> [|vnull;vnull;vnull;vnull|]
	| 5 -> [|vnull;vnull;vnull;vnull;vnull|]
	| 6 -> [|vnull;vnull;vnull;vnull;vnull;vnull|]
	| 7 -> [|vnull;vnull;vnull;vnull;vnull;vnull;vnull|]
	| 8 -> [|vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull|]
	| 9 -> [|vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull|]
	| 10 -> [|vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull|]
	| 11 -> [|vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull|]
	| 12 -> [|vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull|]
	| 13 -> [|vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull|]
	| 14 -> [|vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull|]
	| 15 -> [|vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull|]
	| 16 -> [|vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull|]
	| 17 -> [|vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull|]
	| 18 -> [|vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull|]
	| 19 -> [|vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull|]
	| 20 -> [|vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull|]
	| 21 -> [|vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull|]
	| 22 -> [|vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull|]
	| 23 -> [|vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull|]
	| 24 -> [|vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull|]
	| 25 -> [|vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull|]
	| 26 -> [|vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull|]
	| 27 -> [|vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull|]
	| 28 -> [|vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull|]
	| 29 -> [|vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull|]
	| 30 -> [|vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull|]
	| 31 -> [|vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull|]
	| 32 -> [|vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull;vnull|]
	| n -> Array.make n vnull
let vbool b = if b then VTrue else VFalse
let vprototype proto = VPrototype proto
let vinstance i = VInstance i
let vfunction f = VFunction(f,false)
let vstatic_function f = VFunction(f,true)
let vfield_closure v f = VFieldClosure(v,f)
let vobject o = VObject o
let vint i = VInt32 (Int32.of_int i)
let vint32 i = VInt32 i
let vint64 i = VInt64 i
let vfloat f = VFloat f
let venum_value e = VEnumValue e
let vnative_string s = VNativeString s

let s_expr_pretty e = (Type.s_expr_pretty false "" false (Type.s_type (Type.print_context())) e)

let rec vresolve v = match v with
	| VLazy f -> vresolve (Lazy.force f)
	| _ -> v

let associate_enum_value_pos ve p = match ve with
	| VEnumValue ve ->
		ve.enpos <- Some p
	| _ ->
		()