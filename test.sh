#!/usr/bin/env bash
# End-to-end test of bin/codepeek (run ./build.sh first). CODEPEEK=path tests another binary.
set -uo pipefail
BIN=${CODEPEEK:-$(cd "$(dirname "$0")" && pwd)/bin/codepeek}
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
export HOME=$T/home
mkdir -p "$HOME"
fails=0
check() { # name expected actual
  if [[ $2 == "$3" ]]; then echo "ok   $1"; else
    fails=$((fails + 1))
    printf 'FAIL %s\n--- want\n%s\n--- got\n%s\n' "$1" "$2" "$3"
  fi
}
entries() { find "$HOME/.cache/codepeek" -type f -not -path '*/idx/*' 2>/dev/null | sort; }
segments() { find "$HOME/.cache/codepeek" -name '*.seg' 2>/dev/null | sort; }

git init -q "$T/repo" && cd "$T/repo" || exit 1
mkdir src
cat > src/a.ts <<'EOF'
export function save(x: number) { return x }
// save(1) in a comment
const s = "save(2) in a string"
export const run = () => save(3)
class Repo { store() { this.save(4) } }
EOF
cat > src/b.tsx <<'EOF'
export function Page() {
  return <Card title={`save(5)`}>{save(6)}</Card>
}
EOF
cat > src/c.blood <<'EOF'
pub fn save(x: u64) -> u64 { x }
// save(1) in a comment
fn caller() needs { std.sys.Fs } {
    let s = "save(2) ${save(3)} \"save(4)\""
    let r = r#"save(5)"#
    let c = '"'
    save(6)
}
EOF
echo 'ignored.ts' > .gitignore
echo 'save(99)' > ignored.ts
git add -A && git -c user.name=t -c user.email=t@t commit -qm init || exit 1

check def 'src/a.ts:1 function save
src/c.blood:1 fn save' "$("$BIN" def save)"
check "callers grouped by definition, per language (no comments, strings or ignored files)" '== src/a.ts (2)
src/a.ts:4 run
src/b.tsx:2 Page
== src/c.blood (2)
src/c.blood:4 caller
src/c.blood:7 caller
== ambiguous: member call or unresolved import (1)
src/a.ts:5 store' "$("$BIN" callers save)"
check "jsx component is a call" 'src/b.tsx:2 Page' "$("$BIN" callers Card)"
check "paths relative to cwd" 'a.ts:1 function save
c.blood:1 fn save' "$(cd src && "$BIN" def save)"

before=$(entries)
check "cache filled" 3 "$(echo "$before" | wc -l | tr -d ' ')"
git worktree add -q "$T/wt" -b other
touch "$T/stamp"
check "worktree gives the same answer" "$("$BIN" callers save)" "$(cd "$T/wt" && "$BIN" callers save)"
check "worktree adds no entries" "$before" "$(entries)"
check "worktree rewrites no entries" "" "$(find "$HOME/.cache/codepeek" -type f -newer "$T/stamp")"

# the second checkout is answered from the cache: plant a marker in one entry and see it come out
entry=$(grep -l $'\tPage\t' $(entries))
cp "$entry" "$T/saved"
body=$(sed '$d' "$entry" | sed $'s/\tPage\t/\tFromCache\t/')
printf '%s\n%s\n' "$body" "$(printf '%s\n' "$body" | shasum | cut -c1-40)" > "$entry"
check "answer comes from the cache" 'src/b.tsx:2 FromCache' "$(cd "$T/wt" && "$BIN" callers Card)"
echo garbage > "$entry"
check "corrupt entry is re-parsed" 'src/b.tsx:2 Page' "$("$BIN" callers Card)"
check "corrupt entry is repaired" "$(cat "$T/saved")" "$(cat "$entry")"

echo 'export function later() { save(7) }' >> src/a.ts
echo 'export const fresh = () => save(8)' > src/new.ts
check "dirty and untracked edits are seen" '== src/a.ts (4)
src/a.ts:4 run
src/a.ts:6 later
src/b.tsx:2 Page
src/new.ts:1 fresh
== src/c.blood (2)
src/c.blood:4 caller
src/c.blood:7 caller
== ambiguous: member call or unresolved import (1)
src/a.ts:5 store' "$("$BIN" callers save)"
rm src/new.ts src/b.tsx
check "deleted files disappear silently" 'codepeek: no definition named Card, and no calls of it' "$("$BIN" callers Card 2>&1)"

printf 'export const Amp = () => <p>A & B &nbsp; {save(9)}</p>\n' > src/amp.tsx
check "bare ampersand in JSX parses" 'src/amp.tsx:1 Amp' "$("$BIN" callers save 2>&1 | grep amp)"
rm src/amp.tsx

echo 'function (((' > src/bad.ts
check "an unparsed file that cannot change the answer is not reported" '' "$("$BIN" def save 2>&1 >/dev/null)"
printf 'save (((\n' > src/bad.ts; printf 'save (((\n' > src/bad2.ts
check "unparsed files that may hold the name: one line" 'codepeek: approximate (parse errors): src/bad.ts, src/bad2.ts' "$("$BIN" def save 2>&1 >/dev/null)"
rm src/bad2.ts
# a tagged template with type arguments does not parse; the calls must still be found
printf 'export function q() { return sql<T>`a ${save(1)} save(2)` }\nexport function z() { m(/customer'\''s `/); save("save(3)") }\n' > src/bad.ts
check "unparsed file falls back to a token scan" 'src/bad.ts:1 q
src/bad.ts:2 z' "$("$BIN" callers save 2>/dev/null | grep bad)"
printf 'export const x = 1\n' > src/locked.ts && chmod 000 src/locked.ts
check "unreadable file is reported" 1 "$("$BIN" def save 2>&1 >/dev/null | grep -c 'src/locked.ts: cannot read')"

# C: the grammar, and the token scan when a file does not parse (kernel annotations)
git init -q "$T/c" && cd "$T/c" || exit 1
printf '#define LIMIT 3\nstruct s { int x; };\nint add(int a) { return a + LIMIT; }\n' > ok.c
printf 'int add(int a);\nstatic const struct ops o = { .run = add };\n' > ops.h
printf 'static int __init boot(struct s *p)\n__releases(x)\n{\n\t// add(0)\n\tpr("${add(9)}");\n\treturn add(p->x) + p->hook(1);\n}\n#define TWICE(a) \\\n\tadd(a)\n' > bad.c
check "c definitions" 'ok.c:3 function add' "$("$BIN" def add 2>/dev/null)"
check "c definition in an unparsed file, with its range" 'bad.c:1-7 function boot' "$("$BIN" def boot 2>/dev/null)"
check "c callers: calls, macro bodies and function pointers" 'bad.c:6 boot
bad.c:9 TWICE
ops.h:2 o ref' "$("$BIN" callers add 2>/dev/null)"
check "c outline" '1 macro LIMIT
2 struct s
3 function add' "$("$BIN" outline ok.c)"

# commands on a second repo: a TS workspace with a homonym, and Blood
git init -q "$T/ws" && cd "$T/ws" || exit 1
mkdir -p pkg/db/src jobs app
echo '{"name":"@x/db","exports":{".":{"types":"./src/db.ts"}}}' > pkg/db/package.json
echo 'export * from "./client";' > pkg/db/src/db.ts
printf 'export function conn() {\n  return "needle"\n}\n' > pkg/db/src/client.ts
printf 'export function conn() {\n  return 2\n}\n' > jobs/conn.ts
printf 'import { conn } from "@x/db"\nexport { conn }\n' > app/re.ts
printf 'import {\n  conn,\n} from "./re"\nimport { conn as other } from "../jobs/conn"\nexport function one() {\n  return conn()\n}\nexport function two() {\n  return other()\n}\nexport function three() {\n  return one() + pool.conn()\n}\n' > app/use.ts
cat > app/s.blood <<'EOF'
pub struct Box {
    n: u64,
}
pub fn unit(x: u64) -> u64 needs { std.sys.Fs } {
    helper(x)
}
const GREETING: str = """
    hello
    """
fn helper(x: u64) -> u64 { x }
test "helper works" {
    let _ = helper(1)
}
EOF
git add -A && git -c user.name=t -c user.email=t@t commit -qm init || exit 1

check "imports, re-exports, workspace packages and aliases pick the definition" '== jobs/conn.ts (1)
app/use.ts:9 two
== pkg/db/src/client.ts (1)
app/use.ts:6 one
== ambiguous: member call or unresolved import (1)
app/use.ts:12 three' "$("$BIN" callers conn)"
check "PATH picks one definition" '== jobs/conn.ts (1)
app/use.ts:9 two
== ambiguous: member call or unresolved import (1)
app/use.ts:12 three' "$("$BIN" callers conn jobs)"
check "transitive callers" '== pkg/db/src/client.ts (2)
app/use.ts:6 one
[2] app/use.ts:12 three > one
== ambiguous: member call or unresolved import (1)
app/use.ts:12 three' "$("$BIN" callers conn pkg/ --depth 3)"
check "outline with ranges" '1-3 struct Box
4-6 fn unit
7-9 const GREETING
10 fn helper' "$("$BIN" outline app/s.blood)"
check "outline from a subdirectory" '1-3 function conn' "$(cd jobs && "$BIN" outline conn.ts)"
check "show prints the source" '== app/s.blood:4-6 fn unit
pub fn unit(x: u64) -> u64 needs { std.sys.Fs } {
    helper(x)
}' "$("$BIN" show unit)"
check "search names the enclosing symbol" 'pkg/db/src/client.ts
 2 conn: return "needle"' "$("$BIN" search 'need[l]e')"
check "search with no match" 'codepeek: no match for zzzz 1' "$(out=$("$BIN" search zzzz 2>&1); echo "$out $?")"
check "search rejects a bad pattern" 2 "$("$BIN" search '(' >/dev/null 2>&1; echo $?)"
check "impact of a clean tree" '' "$("$BIN" impact)"
sed -i.bak 's/"needle"/"changed"/' pkg/db/src/client.ts && rm pkg/db/src/client.ts.bak
check "impact names the changed symbol and its callers" 'pkg/db/src/client.ts:1 conn (1 calls, 1 ambiguous)
 app/use.ts:6 one' "$("$BIN" impact)"
git -c user.name=t -c user.email=t@t commit -qam two
check "impact since a base" 'pkg/db/src/client.ts:1 conn (2 calls, 1 ambiguous)
 app/use.ts:6 one
 [2] app/use.ts:12 three > one' "$("$BIN" impact HEAD~1 --depth 2)"

# references, Rust and ReScript
git init -q "$T/lang" && cd "$T/lang" || exit 1
mkdir -p src res ts
cat > ts/a.ts <<'X'
import { save, other } from "./b"
// run(save)
const s = "run(save)"
export const api = () => ({ createKey: save })
export function each(xs: number[]) { return xs.map(other) }
export function local(save: number) { return String(save) }
X
printf 'export function save() { return 1 }\nexport function other() { return 2 }\n' > ts/b.ts
cat > src/store.rs <<'X'
/* persist(1) /* nested */ */
pub struct Store<'a> { name: &'a str }
impl<'a> Store<'a> {
    pub fn open(name: &'a str) -> Self { Store { name } }
}
pub fn persist(x: u32) -> u32 { x }
X
cat > src/main.rs <<'X'
use crate::store::{persist, Store};
// persist(2)
fn run() {
    let s = r#"persist(3) "x""#;
    let f = 1.0;
    let st = Store::open("persist(4)");
    let v: Vec<u32> = vec![persist(5)];
    let w = v.into_iter().map(persist);
}
X
cat > res/Db.resi <<'X'
let query: string => int
X
cat > res/Db.res <<'X'
/* query("a") /* nested */ */
let query = sql => String.length(sql)
type row = {name: string}
module Inner = {
  let touch = () => query("in")
}
X
cat > res/Use.res <<'X'
// Db.query("b")
let s = `Db.query(${Db.query("c")->Int.toString})`
let direct = () => Db.query("d")
let piped = () => "e"->Db.query
let wired = () => {run: Db.query}
let mapped = xs => xs->Array.map(Db.query)
X
git add -A && git -c user.name=t -c user.email=t@t commit -qm init || exit 1

check "ts reference, not the import, comment, string or parameter" 'ts/a.ts:4 api ref' "$("$BIN" callers save)"
check "ts callback is a reference" 'ts/a.ts:5 each ref' "$("$BIN" callers other)"
check "rust def and outline" '2 struct Store
4 function open
6 function persist' "$("$BIN" outline src/store.rs)"
check "rust calls, macro arguments and references" 'src/main.rs:7 run
src/main.rs:8 run ref' "$("$BIN" callers persist)"
check "rust qualified call" 'src/main.rs:6 run' "$("$BIN" callers open)"
check "rescript definitions" 'res/Db.res:2 function query
res/Db.resi:1 const query' "$("$BIN" def query)"
check "rescript calls, pipes and references" 'res/Db.res:5 touch
res/Use.res:2 s
res/Use.res:3 direct
res/Use.res:4 piped
res/Use.res:5 wired ref
res/Use.res:6 mapped ref' "$("$BIN" callers query)"
check "rescript show" '== res/Use.res:3 function direct
let direct = () => Db.query("d")' "$("$BIN" show direct)"
check "rust search names the symbol" 'src/store.rs
 6 persist: pub fn persist(x: u32) -> u32 { x }' "$("$BIN" search 'fn persis[t]')"
sed -i.bak 's/String.length(sql)/1/' res/Db.res && rm res/Db.res.bak
check "rescript impact" 'res/Db.res:2 query (6 calls)' "$("$BIN" impact | head -1)"
git checkout -q res/Db.res
printf 'pub fn broken( {\n    persist(1)\n}\n' > src/bad.rs
check "unparsed rust falls back to a token scan" 'src/bad.rs:2 broken' "$("$BIN" callers persist 2>/dev/null | grep bad)"
rm src/bad.rs

printf 'pub fn double(x: u64) -> u64 { x }\nfn use_it() {\n    apply(xs, double)\n    let s = "apply(xs, double)"\n}\n' > src/r.blood
check "blood reference" 'src/r.blood:3 use_it ref' "$("$BIN" callers double)"
rm src/r.blood

# JavaScript
git init -q "$T/js" && cd "$T/js" || exit 1
mkdir -p src
printf 'export function save() { return 1 }\n' > src/a.js
printf 'import { save } from "./a.js"\nexport const Page = () => <p>{save()}</p>\n' > src/b.jsx
printf 'import { save } from "./a"\nexport function mod() { return save() }\n' > src/c.mjs
printf 'exports.run = () => save()\n' > src/d.cjs
printf 'import { save } from "./a"\nexport function typed(): number { return save() }\n' > src/e.ts
printf 'function save(){};save();\n' > src/x.min.js
{ printf 'function save(){};save();var a="'; printf 'x%.0s' {1..600}; printf '"\n'; } > src/packed.js
printf '// @generated\nfunction save() {}\n' > src/gen.js
git add -A && git -c user.name=t -c user.email=t@t commit -qm init || exit 1
check "js definitions; minified, packed and generated files have none" 'src/a.js:1 function save' "$("$BIN" def save 2>&1)"
check "js callers across js, jsx, mjs, cjs and ts" 'src/b.jsx:2 Page
src/c.mjs:2 mod
src/d.cjs:1 run
src/e.ts:2 typed' "$("$BIN" callers save)"
check "js outline and show" '1 function run
== src/a.js:1 function save
export function save() { return 1 }' "$("$BIN" outline src/d.cjs; "$BIN" show save)"
check "js search names the symbol" 'src/c.mjs
 2 mod: export function mod() { return save() }' "$("$BIN" search 'function mo[d]')"
sed -i.bak 's/return 1/return 2/' src/a.js && rm src/a.js.bak
check "js impact" 'src/a.js:1 save (4 calls)' "$("$BIN" impact | head -1)"

# routes
git init -q "$T/web" && cd "$T/web" || exit 1
mkdir -p hono ely table nest next/app/api/'(group)'/users/'[id]' ax/src
cat > hono/users.ts <<'X'
import { Hono } from "hono"
export function usersRouter() {
  const router = new Hono()
  router.get("/:id", getUser)
  router.post("/", validate, (c) => c.json({}))
  cache.get("/not-a-route")
  registerExtra(router)
  return router
}
X
cat > hono/app.ts <<'X'
import { Hono } from "hono"
import { usersRouter } from "./users"
const api = new Hono().basePath("/v1")
api.route("/users", usersRouter())
export const app = new Hono().get("/health", health).route("/api", api)
X
printf 'import type { Hono } from "hono"\nexport function registerExtra(router: Hono) {\n  router.put("/:id/extra", extra)\n}\n' >> hono/users.ts
printf 'import axios from "axios"\naxios.post("/client-call", body)\n' > hono/client.ts
cat > ely/pix.ts <<'X'
import { Elysia } from "elysia"
export const pixRoutes = new Elysia({ prefix: "/pix" })
  .get("/keys", listKeys, { detail: {} })
  .group("/admin", (g) => g.delete("/:id", ({ id }) => id))
X
printf 'import { Elysia } from "elysia"\nimport { pixRoutes } from "./pix"\nexport const main = new Elysia({ prefix: "/api" }).use(pixRoutes)\n' > ely/app.ts
printf "import express from 'express'\nconst routes = [\n  { method: 'put', path: '/samples/:id', handlers: [h] },\n]\n" > table/routes.ts
cat > nest/a.controller.ts <<'X'
import { Controller, Get } from '@nestjs/common'
@Controller('tenants')
export class TenantsController {
  @Get(':id')
  @HttpCode(200)
  async find(@Param('id') id: string) {}
}
X
echo 'export async function GET() {}' > next/app/api/'(group)'/users/'[id]'/route.ts
cat > ax/src/main.rs <<'X'
use axum::Router;
mod admin;
fn app() -> Router {
    Router::new().route("/ping", get(ping)).nest("/admin", admin::router())
}
X
cat > ax/src/admin.rs <<'X'
use axum::Router;
pub fn router() -> Router {
    Router::new()
        .route(
            "/users/{id}",
            get(show_user).delete(users::remove),
        )
}
X
git add -A && git -c user.name=t -c user.email=t@t commit -qm init || exit 1
check "routes with prefixes" 'GET /admin/users/{id}  ax/src/admin.rs:6  show_user
DELETE /admin/users/{id}  ax/src/admin.rs:6  users.remove
GET /ping  ax/src/main.rs:4  ping
GET /api/pix/keys  ely/pix.ts:3  listKeys
DELETE /api/pix/admin/:id  ely/pix.ts:4  <inline>
GET /health  hono/app.ts:5  health
GET /api/v1/users/:id  hono/users.ts:4  getUser
POST /api/v1/users  hono/users.ts:5  <inline>
PUT /api/v1/users/:id/extra  hono/users.ts:12  extra
GET /tenants/:id  nest/a.controller.ts:4  find
GET /api/users/[id]  next/app/api/(group)/users/[id]/route.ts:1  GET
PUT /samples/:id  table/routes.ts:3  h' "$("$BIN" routes 2>&1)"
check "routes PATTERN" 'GET /tenants/:id  nest/a.controller.ts:4  find' "$("$BIN" routes tenants)"

# ask, against a stand-in for llama-server: one dimension per word, so ranking is predictable
cat > "$T/fake.py" <<'X'
import base64, json, re, socketserver, struct, sys, zlib
from http.server import BaseHTTPRequestHandler

class H(BaseHTTPRequestHandler):
    def reply(self, body):
        out = json.dumps(body).encode()
        self.send_response(200)
        self.send_header("Content-Length", str(len(out)))
        self.end_headers()
        self.wfile.write(out)

    def do_GET(self):
        self.reply({"data": [{"id": "fake"}]})

    def do_POST(self):
        text = json.loads(self.rfile.read(int(self.headers["Content-Length"])))["input"]
        with open(sys.argv[2], "a") as log:
            log.write("x\n")
        v = [0.0] * 768
        for w in re.findall(r"[a-z]+", text.split(":", 2)[-1].lower()):
            v[zlib.crc32(w.encode()) % 768] += 1.0
        norm = sum(x * x for x in v) ** 0.5 or 1.0
        raw = struct.pack("<768f", *[x / norm for x in v])
        self.reply({"data": [{"embedding": base64.b64encode(raw).decode()}]})

    def log_message(self, *a):
        pass

    def address_string(self):
        return "unix"

socketserver.UnixStreamServer(sys.argv[1], H).serve_forever()
X
python3 "$T/fake.py" "$T/e.sock" "$T/requests" & fake=$!
for _ in {1..50}; do [[ -S $T/e.sock ]] && break; sleep 0.1; done
export CODEPEEK_EMBED_SOCK=$T/e.sock
git init -q "$T/ask" && cd "$T/ask" || exit 1
printf '// refund a payment to the customer\nexport function giveBack() {}\n\nexport function paint() { return "color" }\n' > a.ts
git add -A && git -c user.name=t -c user.email=t@t commit -qm init || exit 1
: > "$T/requests"
check "ask ranks by meaning and reports progress" 'codepeek: indexed 2/2 definitions
a.ts:2 function giveBack' "$("$BIN" ask 'refund payment customer' 2>&1 | head -2)"
check "one request per definition and one for the question" 3 "$(wc -l < "$T/requests" | tr -d ' ')"
git worktree add -q "$T/askwt" -b other
check "another worktree reuses the vectors" 'a.ts:2 function giveBack' "$(cd "$T/askwt" && "$BIN" ask 'refund payment customer' 2>&1 | head -1)"
check "only the question was embedded again" 4 "$(wc -l < "$T/requests" | tr -d ' ')"
kill $fake; wait $fake 2>/dev/null
check "ask without a server fails clearly" "3 codepeek: embedding server not reachable at $T/e.sock (set CODEPEEK_EMBED_SOCK to a llama-server socket)" "$(out=$("$BIN" ask x 2>&1); echo "$? $out")"

# `this.x()` and `self.x()` stay inside their class or impl, even when `x` has several definitions
git init -q "$T/own" && cd "$T/own" || exit 1
printf 'export class A {\n  run() { return this.doIt() }\n  private doIt() { return 1 }\n  other() { return this.inherited() }\n}\n' > a.ts
printf 'export class B {\n  doIt() { return 2 }\n  inherited() { return 3 }\n}\n' > b.ts
printf 'export class C { inherited() {} }\n' > c.ts
printf 'struct S<T>(T);\nimpl<T> Run for S<T> {\n    fn go(&self) { self.step() }\n}\nimpl<T> S<T> {\n    fn step(&self) {}\n}\n' > a.rs
printf 'struct U;\nimpl U {\n    fn step(&self) {}\n}\n' > b.rs
git add -A && git -c user.name=t -c user.email=t@t commit -qm init || exit 1
check "this.x() is a caller of its own class; an inherited one stays ambiguous" '== a.ts (1)
a.ts:2 run
== b.ts (0)
== b.ts (0)
== c.ts (0)
== ambiguous: member call or unresolved import (1)
a.ts:4 other' "$("$BIN" callers doIt; "$BIN" callers inherited)"
sed -i.bak 's/return 1/return 10/' a.ts; sed -i.bak 's/fn step(&self) {}/fn step(\&self) { let _ = 1; }/' a.rs; rm ./*.bak
check "impact follows this.x() and self.x()" 'a.rs:6 step (1 calls)
 a.rs:3 go
a.ts:3 doIt (1 calls)
 a.ts:2 run' "$("$BIN" impact)"

# empty answers, PATH filter, callbacks, callees, routes in show, tests
git init -q "$T/imp" && cd "$T/imp" || exit 1
mkdir -p svc test
cat > svc/cash-out.service.ts <<'X'
import { eq } from "drizzle-orm"
import { reserve as hold } from "./ledger"
export interface Adapter { id: string }
export async function execute(db: Db) {
  eq(1, 2)
  await hold(1)
  return enqueue(db)
}
export function enqueue(db: Db) { db.insert(1); return new Box().put() }
X
printf 'export function reserve(n: number) { return n }\nexport class Box { put() {} }\n' > svc/ledger.ts; printf 'export class Bag { put() {} }\n' > svc/bag.ts
cat > svc/idempotency.ts <<'X'
export function withIdempotency(o: Opts) { return o.operation() }
export function withUnauth(operation: Op) { return operation() }
export function api(db: Db) {
  return withIdempotency({ operation: async () => execute(db), done() { execute(db) } })
}
X
cat > svc/routes.ts <<'X'
import { Hono } from "hono"
import { execute } from "./cash-out.service"
export const app = new Hono()
app.post("/cash-out", async (c) => {
  return execute(c)
})
app.get("/run", execute)
X
printf 'import { execute } from "../svc/cash-out.service"\nexport function t1() { execute(1) }\nexport function t2() { execute(2); hold("enqueue") }\n' > test/a.test.ts
printf 'export interface BigInt {}\nexport function eq() {}\n' > test/helpers.ts
printf 'export function wipe(db: Db) { BigInt(1); db.put(); reserve(2) }\n' > svc/wipe.ts
printf 'export class Only { del() {} }\n' > svc/only.ts
printf 'export function drop(map: any) { map.del(); BigInt(1) }\n' > svc/drop.ts
git add -A && git -c user.name=t -c user.email=t@t commit -qm init || exit 1
run() { local out rc; out=$("$BIN" "$@" 2>&1); rc=$?; printf '%s\n%s' "$out" "$rc"; }

check "search PATH is a substring, like elsewhere" 'svc/cash-out.service.ts
 9 enqueue: export function enqueue(db: Db) { db.insert(1); return new Box().put() }
0' "$(run search 'function enqueue' cash-out)"
check "search PATH matching nothing" 'codepeek: infra/nope matches no file
1' "$(run search enqueue infra/nope)"
check "unknown name" 'codepeek: no definition named nope
1' "$(run def nope)"
check "name outside PATH" 'codepeek: no definition of execute in a file matching ledger
1' "$(run show execute ledger)"
check "PATH matching no source file" 'codepeek: infra/nope matches no source file
1' "$(run callers execute infra/nope)"
check "a type has no calls" 'codepeek: no calls of Adapter (Adapter is a interface; try codepeek search Adapter)
1' "$(run callers Adapter)"
check "no route" 'codepeek: no route matching /v9
1' "$(run routes /v9)"
check "clean impact" 'codepeek: no changed symbols since HEAD
1' "$(run impact)"
check "unknown flag" 'codepeek: unknown flag -i (see codepeek --help; put `--` before a PATTERN starting with `-`)
2' "$(run search -i cash)"
check "-- takes a PATTERN starting with a dash" 'codepeek: no match for -zz
1' "$(run search -- -zz)"
check "exit codes are in --help" 1 "$("$BIN" def --help | grep -c 'Exit: 0 results, 1 nothing found')"
check "object callbacks are not callers, rows appear once, tests are summed" 'svc/idempotency.ts:4 api
svc/routes.ts:5 <top>
svc/routes.ts:7 <top> ref
tests (2): test/a.test.ts (2)' "$("$BIN" callers execute --depth 3)"
check "--no-tests" 'svc/idempotency.ts:4 api
svc/routes.ts:5 <top>
svc/routes.ts:7 <top> ref' "$("$BIN" callers execute --no-tests)"
check "search sums up tests" 'tests (1): test/a.test.ts (1)' "$("$BIN" search enqueue | tail -1)"
check "search --no-tests" 0 "$("$BIN" search enqueue --no-tests | grep -c test)"
sed -i.bak 's/return enqueue(db)/return enqueue(db) /' svc/cash-out.service.ts && rm svc/cash-out.service.ts.bak
check "impact sums up tests" ' tests (2): test/a.test.ts (2)' "$("$BIN" impact | tail -1)"
check "impact --no-tests" 0 "$("$BIN" impact --no-tests | grep -c test)"
git checkout -q svc
check "callees: imports, aliases, library names, ambiguity" '== svc/cash-out.service.ts:4-8 execute
 6 reserve svc/ledger.ts:1
 7 enqueue svc/cash-out.service.ts:9
 not in repo: eq
== svc/cash-out.service.ts:9 enqueue
 9 Box svc/ledger.ts:2
 9 put svc/ledger.ts:2
 not in repo: insert' "$("$BIN" callees execute; "$BIN" callees enqueue)"
check "callees: member calls are marked, test files and interfaces are not targets" '== svc/drop.ts:1 drop
 1 del svc/only.ts:1 (by name)
 not in repo: BigInt' "$("$BIN" callees drop)"
check "callees of a route" '== svc/routes.ts:4-6 POST /cash-out
 5 execute svc/cash-out.service.ts:4' "$("$BIN" callees 'POST /cash-out')"
check "show takes a route with an inline handler" '== svc/routes.ts:4-6 route POST /cash-out  <inline>
app.post("/cash-out", async (c) => {
  return execute(c)
})' "$("$BIN" show 'POST /cash-out')"
check "show takes a route and follows its named handler" '== svc/routes.ts:7 route GET /run  execute
== svc/cash-out.service.ts:4-8 function execute' "$("$BIN" show 'GET /run' | grep '^==')"

# the inverted index; a fresh HOME is a cold cache
export HOME=$T/home-idx
git init -q "$T/idx" && cd "$T/idx" || exit 1
printf 'export function hit() { return 1 }\n' > a.ts
printf 'import { hit } from "./a"\nexport function one() { hit() }\n' > b.ts
printf 'export function unrelated() {}\n' > c.ts
commit() { git add -A && git -c user.name=t -c user.email=t@t commit -qm x; }
commit || exit 1
want='b.ts:2 one'
check "index: first query" "$want" "$("$BIN" callers hit 2>&1)"
check "index: one segment" 1 "$(segments | wc -l | tr -d ' ')"
other=$(grep -l $'\tunrelated\t' $(entries))
echo garbage > "$other"
check "index: a query reads only the files naming it" "$want garbage" "$("$BIN" callers hit 2>&1) $(cat "$other")"
git worktree add -q "$T/idxwt" -b other
check "index: another worktree shares it" "$want 1" "$(cd "$T/idxwt" && "$BIN" callers hit 2>&1) $(segments | wc -l | tr -d ' ')"

printf 'CMI1 garbage' > "$(segments)"
check "index: a damaged segment is rebuilt, not read as empty" "codepeek: damaged index segment, rebuilding
$want" "$("$BIN" callers hit 2>&1)"
check "index: the rebuilt segment is clean" "$want" "$("$BIN" callers hit 2>&1)"
seg=$(segments)
printf 'X' | dd of="$seg" bs=1 seek=$(($(wc -c < "$seg") - 20)) conv=notrunc 2>/dev/null
check "index: one flipped byte is noticed" "codepeek: damaged index segment, rebuilding
$want" "$("$BIN" callers hit 2>&1)"
mv "$(segments)" "$T/aside"
check "index: a deleted segment is rebuilt" "$want 1" "$("$BIN" callers hit 2>&1) $(segments | wc -l | tr -d ' ')"

git checkout -qb feature
printf 'import { hit } from "./a"\nexport function two() { hit() }\n' > d.ts && commit
check "index: a branch with more callers" "$want
d.ts:2 two" "$("$BIN" callers hit 2>&1)"
git checkout -q other 2>/dev/null || git checkout -q -
check "index: switching back forgets them" "$want" "$("$BIN" callers hit 2>&1)"
printf 'export function three() { hit() }\n' >> c.ts
check "index: a dirty file" "$want
c.ts:2 three" "$("$BIN" callers hit 2>&1)"
git checkout -q c.ts
git rm -q b.ts
check "index: a deleted file" 'codepeek: no calls of hit found' "$("$BIN" callers hit 2>&1)"
git reset -q --hard
check "index: def in an unchanged file" 'c.ts:1 function unrelated' "$("$BIN" def unrelated 2>/dev/null)"

# many small updates are merged, and the answer keeps every file
for i in {1..12}; do
  printf 'import { hit } from "./a"\nexport function m%s() { hit() }\n' "$i" > "m$i.ts" && commit
  "$BIN" def hit >/dev/null 2>&1
done
check "index: segments are merged" yes "$([[ $(segments | wc -l) -le 9 ]] && echo yes || segments)"
check "index: every file survives the merge" 13 "$("$BIN" callers hit 2>&1 | wc -l | tr -d ' ')"

# processes racing on a cold index all answer in full
want=$("$BIN" callers hit)
export HOME=$T/home-par
for i in {1..8}; do "$BIN" callers hit > "$T/par$i" 2>&1 & done
wait
for i in {1..8}; do check "index: concurrent cold run $i" "$want" "$(cat "$T/par$i")"; done
check "index: and after them" "$want" "$("$BIN" callers hit 2>&1)"

# TS receivers: which definition a member call reaches
export HOME=$T/home-ts
git init -q "$T/rx" && cd "$T/rx" || exit 1
cat > obj.ts <<'X'
export const keys = {
  lists: () => ["a"],
  detail: (id: string) => [...keys.lists(), id],
}
export const other = { lists: () => ["b"], get: () => 1 }
X
cat > use.ts <<'X'
import { keys } from "./obj"
import * as ns from "./ns"
export function a() { return keys.lists() }
export function b(map: Map<string, number>) { return map.get("x") }
export function c() { const m = new Map(); return m.get("x") }
export function d(x: any) { return x.get("x") }
export function e() { return ns.helper() }
X
printf 'export function helper() {}\n' > ns.ts
cat > hom.ts <<'X'
export class Adapter {
  private expired() { return 1 }
  opts() { return { expired: () => this.expired() } }
  run() { return new Adapter().opts() }
}
X
cat > iface.ts <<'X'
export interface Port { charge(n: number): void }
export interface Column { render?: (v: string) => string }
export class Alpha implements Port { charge(n: number) {} }
export class Beta implements Port { charge(n: number) {} }
export function pay(port: Port) { port.charge(1) }
export function direct(a: Alpha) { a.charge(2) }
export const columns: Column[] = [{ render: (v) => v }]
export function table(col: Column) { col.render?.("x") }
export class Holder { constructor(private port: Alpha) {} go() { this.port.charge(3) } }
export function fresh() { new Beta().charge(4) }
export function boot(root: unknown) { createRoot(root).render("x") }
X
printf 'import { createRoot } from "react-dom"\n' | cat - iface.ts > t && mv t iface.ts
cat > ambient.ts <<'X'
export function persist() {}
export function withParam(persist: () => void) { persist() }
export async function lazy() { const { persist } = await import("./ambient"); persist() }
export default persist
X
printf 'export interface Opts { onExpire: () => void }\nexport function request(opts: Opts) { opts.onExpire() }\n' > req.ts
printf 'import { request } from "./req"\nexport function caller() { request({ onExpire: () => 1 }) }\n' > handed.ts
git add -A && git -c user.name=t -c user.email=t@t commit -qm init || exit 1
check "object functions: the receiver names the object" '== obj.ts:2 (2)
obj.ts:3 detail
use.ts:3 a
== obj.ts:5 (0)' "$("$BIN" callers lists 2>&1)"
check "library receivers are not callers; an unknown one is marked unsure" 'codepeek: unsure: no resolved caller of get; 1 ambiguous call sites listed
== ambiguous: member call or unresolved import (1)
use.ts:6 d' "$("$BIN" callers get 2>&1)"
check "namespace import" 'use.ts:7 e' "$("$BIN" callers helper)"
check "same-file homonyms: this.x() reaches the class method only" '== hom.ts:2 (1)
hom.ts:3 expired
== hom.ts:3 (0)' "$("$BIN" callers expired 2>&1)"
check "PATH as file:line picks one definition" '== hom.ts:2 (1)
hom.ts:3 expired' "$("$BIN" callers expired hom.ts:2)"
check "interface calls reach every implementation; typed and new receivers only theirs" '== iface.ts:4 (3)
iface.ts:6 pay
iface.ts:7 direct
iface.ts:10 go
== iface.ts:5 (2)
iface.ts:6 pay
iface.ts:11 fresh' "$("$BIN" callers charge)"
check "object literals take their declared type; a package call chain is not ours" 'iface.ts:9 table' "$("$BIN" callers render)"
check "a parameter shadows, a dynamic import does not, export default is no call" 'ambient.ts:3 lazy' "$("$BIN" callers persist 2>&1)"
check "a callback handed to a module is reached through its option type" 'req.ts:2 request' "$("$BIN" callers onExpire 2>&1)"
printf 'export function broken() { return sql<T>`a` }\nexport const P = () => <B on={persist} />\n' > un.tsx
check "unparsed tsx: a JSX attribute is a reference" 'un.tsx:2 P ref' "$("$BIN" callers persist 2>/dev/null | grep un.tsx)"


# Go and Java (grammars), Python, shell, SQL and Makefile (line extractors)
git init -q "$T/more" && cd "$T/more" || exit 1
mkdir pkg
printf 'package main\n\nfunc save(x int) int { return x }\nfunc main() { run(save); save(1) }\n' > a.go
printf 'package pkg\n\nfunc save() {}\nfunc Use() { save() }\n' > pkg/b.go
printf 'class A {\n  static int save(int x) { return x; }\n  void store() { save(1); this.flush(); }\n  void flush() {}\n}\n' > A.java
printf 'def save(x,\n         y=1):\n    s = "save(8)"  # save(9)\n    return x\n\nclass Repo:\n    def store(self):\n        return save(f"{self.a.strip()} save(7)")\n\nsave(2)\n' > a.py
printf 'save() {\n  echo "save $(helper x)" # save\n}\nhelper() { true; }\nmain() {\n  cat <<END\nsave inside\nEND\n  A=1 save b && helper\n  trap save EXIT\n}\n' > a.sh
printf -- '-- create table no (x int);\nCREATE TABLE public.users (id int);\nCREATE INDEX users_i ON public.users (id);\nCREATE FUNCTION touch() RETURNS trigger AS $$\nBEGIN insert into audit values (1); return new; END $$ LANGUAGE plpgsql;\nCREATE TRIGGER tt BEFORE INSERT ON users FOR EACH ROW EXECUTE FUNCTION touch();\n' > a.sql
printf '.PHONY: all build\nX := y\nall: build lint ## can'\''t stop\nbuild:\n\t@echo hi \\\n --tag x: y\nlint: build\n\t$(MAKE) -C . build\n' > Makefile
check "go outline" '3 function save
4 function main' "$("$BIN" outline a.go)"
check "go callers: a bare name is the package of its directory" '== pkg/b.go (1)
pkg/b.go:4 Use' "$("$BIN" callers save pkg/ 2>/dev/null | grep -A1 '^== pkg')"
check "java callers" 'A.java:3 store' "$("$BIN" callers flush 2>/dev/null)"
check "java outline" '1-5 class A
 2 method save
 3 method store
 4 method flush' "$("$BIN" outline A.java)"
check "python outline: a signature over two lines" '1-4 function save
6-8 class Repo
 7-8 method store' "$("$BIN" outline a.py)"
check "python callers skip strings and comments" 'a.py:8 store
a.py:10 <top>' "$("$BIN" callers save 2>/dev/null | grep py:)"
check "python f-string fields are code" 'a.py:8 store' "$("$BIN" callers strip 2>/dev/null)"
check "shell callers skip strings, comments and here-documents" 'a.sh:9 main
a.sh:10 main ref' "$("$BIN" callers save 2>/dev/null | grep sh:)"
check "shell callees" '== a.sh:5-11 main
 9 save a.sh:1
 9 helper a.sh:4
 not in repo: cat' "$("$BIN" callees main a.sh)"
check "sql definitions" '2 table public.users
3 index users_i
4-5 function touch
6 trigger tt' "$("$BIN" outline a.sql)"
check "sql callers of a table" 'a.sql:3 users_i
a.sql:6 tt' "$("$BIN" callers users 2>/dev/null)"
check "make targets" '3 target all
4-6 target build
7-8 target lint' "$("$BIN" outline Makefile)"
check "make prerequisites and recursive make are calls" 'Makefile:3 all
Makefile:7 lint
Makefile:8 lint' "$("$BIN" callers build 2>/dev/null)"

# text and config files; env files that are not examples are never read out
printf '# Title\n## Install\n```\n# not\n```\nrun npm\n## Use\n' > R.md
printf '{\n  "a": {"b": 1,\n    "c": [ {"d": 2} ]},\n  "e": "x"\n}\n' > c.json
printf 'services:\n  web:\n    image: nginx\n  db:\n    cmd: |\n      not: akey\nversion: 3\n' > c.yaml
printf 'name = "x"\n[target.'\''cfg(os = "a")'\''.dependencies]\nfoo = "1"\n' > c.toml
printf 'FROM node:22 AS build\nRUN x\nFROM nginx\n' > Dockerfile
echo 'API_KEY=example' > .env.example
echo 'API_KEY=hidden-value' > .env
echo 'API_KEY=hidden-value' > doppler.env
check "markdown outline, fences skipped" '1-7 h1 Title
 2-6 h2 Install
 7 h2 Use' "$("$BIN" outline R.md)"
check "json, yaml and toml outlines show top keys" '2-3 key a
4 key e
1-6 key services
7 key version
1 key name
2-3 table target.'\''cfg(os = "a")'\''.dependencies
1-2 stage build
3 stage nginx' "$("$BIN" outline c.json; "$BIN" outline c.yaml; "$BIN" outline c.toml; "$BIN" outline Dockerfile)"
check "show a key path" '== c.yaml:4-6 key services.db
  db:
    cmd: |
      not: akey' "$("$BIN" show services.db)"
check "show a heading" '== R.md:2-6 h2 Install' "$("$BIN" show Install | head -1)"
check "search groups under the key path or heading" 'R.md
 6 Install: run npm
c.yaml
 3 services.web.image: image: nginx' "$("$BIN" search 'run npm|image:')"
check "env values: examples only" '.env.example
 1 API_KEY: API_KEY=example' "$("$BIN" search API_KEY)"
check "env values: show" '== .env.example:1 var API_KEY
API_KEY=example' "$("$BIN" show API_KEY)"
check "env values: outline refuses" 'codepeek: .env: env file, not read (it may hold secrets)' "$("$BIN" outline .env 2>&1)"
# secret-looking values never come out (all values below are fake)
mkdir sec
printf 'services:\n  db:\n    environment:\n      POSTGRES_PASSWORD: fakepw123\n      DATABASE_URL: postgres://app:fakeurlpw@db:5432/x\n    cert: |\n      -----BEGIN PRIVATE KEY-----\n      FAKEKEYBODY\n      -----END PRIVATE KEY-----\n  password: |\n    fakeblock1\nenv:\n  - name: DB_PASSWORD\n    value: fakek8s1\n' > sec/c.yaml
printf '{"clientSecret": "fakejson1", "a": {"apiKey":"fakejson2"}}\n' > sec/c.json
printf 'password = "faketoml1"\ndsn="Server=x;Password=fakeconn1;"\n' > sec/c.toml
printf 'export TOKEN=fakesh111\nmysql --password fakeflag1\ncurl -H "Authorization: Bearer fakebearer1" x\n' > sec/a.sh
printf "CREATE ROLE a PASSWORD 'fakesql11';\n" > sec/a.sql
printf 'export function f() {\n  const apiKey = "fakets111"\n  const s = process.env.JWT_SECRET ?? "fakets222"\n  return "ghp_FAKE00000000000000000000"\n}\n' > sec/a.ts
printf 'h:5432:d:u:fakepgpass\n' > sec/.pgpass
leaked=$({ "$BIN" search . sec; "$BIN" show f sec; "$BIN" show services.db; "$BIN" show password; "$BIN" show apiKey sec; "$BIN" outline sec/c.yaml; "$BIN" outline sec/.pgpass; } 2>&1 | grep -oE 'fake(pw|urlpw|block|k8s|json|toml|conn|sh1|flag|bearer|sql|ts|pgpass)[0-9a-z]*|FAKEKEYBODY|ghp_FAKE[0-9]*' | sort -u)
check "secrets are redacted in search, show and outline" "" "$leaked"
check "redaction keeps the line readable" ' 2 f: const apiKey = "[redacted]"' "$("$BIN" search 'apiKey =' sec/a.ts | tail -1)"
rm -r sec
# table and migrations read the files as text (fixtures are never executed)
mkdir -p db/migrations
printf 'CREATE TABLE users (id uuid PRIMARY KEY, name text, old text);\n' > db/migrations/001_init.sql
printf 'ALTER TABLE users ADD COLUMN age integer NOT NULL;\nALTER TABLE users DROP COLUMN old;\nCREATE INDEX users_name ON users (name);\n' > db/migrations/002_age.sql
table=$("$BIN" table users 2>&1)
for want in id name age users_name 001_init 002_age; do
  check "table mentions $want" yes "$(grep -q "$want" <<<"$table" && echo yes || echo no)"
done
check "a dropped column is not listed as current" no "$(grep -qE '^ *old +text' <<<"$table" && echo yes || echo no)"
check "migrations flags risks" yes "$("$BIN" migrations 2>&1 | grep -q '!' && echo yes || echo no)"
rm -r db
# atlas.sum decides the order: here 00305 runs before 0142, so the column ends up dropped
mkdir -p db/migrations
printf 'CREATE TABLE t (id int);\n' > db/migrations/0001_a.sql
printf 'ALTER TABLE t ADD COLUMN gone int;\n' > db/migrations/00305_b.sql
printf 'ALTER TABLE t DROP COLUMN gone;\n' > db/migrations/0142_c.sql
printf 'h1:x\n0001_a.sql h1:x\n00305_b.sql h1:x\n0142_c.sql h1:x\n' > db/migrations/atlas.sum
check "atlas.sum order wins over numbers" no "$("$BIN" table t 2>&1 | grep -qE '^ *gone ' && echo yes || echo no)"
rm -r db
# overview: a two-package repo built here, so every number below is known
git init -q "$T/ov" && cd "$T/ov" || exit 1
mkdir -p apps/api/src apps/api/test packages/lib/src/db/migrations
printf '{"name":"api","scripts":{"start":"TOKEN=fakeov111 bun src/main.ts"}}\n' > apps/api/package.json
printf '{"name":"@x/lib","exports":{".":"./src/index.ts"}}\n' > packages/lib/package.json
printf 'export function helper() { return 1 }\n' > packages/lib/src/index.ts
printf 'import { Hono } from "hono"\nimport { helper } from "@x/lib"\nconst app = new Hono()\napp.get("/a", () => helper())\napp.post("/b", () => helper())\nexport const x = () => helper()\nserve(app)\n' > apps/api/src/main.ts
printf 'import { helper } from "@x/lib"\nhelper(); helper()\n' > apps/api/test/a.test.ts
printf 'CREATE TABLE a (id int);\nCREATE TABLE b (id int);\n' > packages/lib/src/db/migrations/001.sql
git add -A && git -c user.name=t -c user.email=t@t commit -qm init || exit 1
ov=$("$BIN" overview 2>&1)
for want in ' apps/api/ 2 (ts 2), 2 routes, 1 tests' ' apps/api/ -> packages/lib/ 1' ' files: apps/api/src/main.ts' \
  '== tables: 2 after folding packages/lib/src/db/migrations (`codepeek table NAME`)' ' helper 3  packages/lib/src/index.ts:1'; do
  check "overview: $want" yes "$(grep -qxF -- "$want" <<<"$ov" && echo yes || echo no)"
done
check "overview hides secrets in scripts" no "$(grep -q fakeov111 <<<"$ov" && echo yes || echo no)"
check "overview: warm equals cold" "$ov" "$("$BIN" overview 2>&1)"
echo 'export const y = () => helper()' >> apps/api/src/main.ts
git -c user.name=t -c user.email=t@t commit -qam more
check "overview follows a new commit" ' helper 4  packages/lib/src/index.ts:1' "$("$BIN" overview | grep ' helper ')"
find "$HOME/.cache/codepeek" -name overview -exec sh -c 'echo junk >> "$1"' _ {} \;
check "overview rebuilds a damaged pack" ' helper 4  packages/lib/src/index.ts:1' "$("$BIN" overview | grep ' helper ')"
check "overview PATH scopes" '2 source files under apps/api/: ts 2' "$(cd apps && "$BIN" overview api | head -1)"
check "overview of an unknown folder" 1 "$("$BIN" overview nope >/dev/null 2>&1; echo $?)"
printf 'export function f%s() {}\nf%s()\nf%s()\n' $(for i in $(seq 1 400); do echo "$i $i $i"; done) > big.ts
for i in $(seq 1 60); do mkdir -p "very-long-folder-name-for-the-size-cap-$i" && echo 'export const a = 1' > "very-long-folder-name-for-the-size-cap-$i/a.ts"; done
check "overview stays under 6 KB" yes "$([[ $("$BIN" overview | wc -c) -le 6000 ]] && echo yes || echo no)"
# task: words, names and git history together, with no embedding server
export CODEPEEK_EMBED_SOCK=$T/none.sock
git init -q "$T/task" && cd "$T/task" || exit 1
mkdir -p src test
printf 'export function refundCharge(id: string) { return id }\n' > src/refund.ts
printf 'import { refundCharge } from "./refund"\nexport function handleWebhook() { return refundCharge("a") }\n' > src/webhook.ts
printf 'import { refundCharge } from "../src/refund"\nrefundCharge("b")\n' > test/refund.test.ts
printf 'export const limit = 1\n' > src/settings.ts
printf 'export function paint() { return "color" }\n' > src/theme.ts
commit() { git add -A && git -c user.name=t -c user.email=t@t commit -qm "$1"; }
commit init || exit 1
echo '// x' >> src/settings.ts; commit 'fix: estorno duplicado' || exit 1
# a later commit, so recency alone would not put settings.ts first
echo '// y' >> src/theme.ts; commit 'chore: colors' || exit 1
got=$("$BIN" task 'Refund charges twice' 2>"$T/note")
check "task puts the file named and defining it first, with symbol, caller and test" 'src/refund.ts  [path refund; text]
  1 refundCharge
  callers of refundCharge: src/webhook.ts:2 handleWebhook
  tests: test/refund.test.ts' "$(head -4 <<<"$got")"
check "task leaves unrelated files out of the top" 0 "$(head -1 <<<"$got" | grep -c theme)"
check "task says it ranks without the server" 'codepeek: no embedding server, ranked by words and history' "$(cat "$T/note")"
check "task finds a file only its commit message names" 'src/settings.ts  [past commits]' "$("$BIN" task 'estorno' 2>/dev/null | head -1)"
check "task with nothing to search for" 1 "$("$BIN" task 'the and of' >/dev/null 2>&1; echo $?)"
check "task stays under 3 KB" yes "$([[ $("$BIN" task 'refund webhook paint limit' 2>/dev/null | wc -c) -le 3000 ]] && echo yes || echo no)"

cd "$T/repo" || exit 1
echo "failures: $fails"
[[ $fails == 0 ]]
