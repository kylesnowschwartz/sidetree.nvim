# Index process protocol

The Lua side of the plugin starts one long-lived index process per Neovim instance
(`index/`, written in Blood) and talks to it over stdin and stdout. Each message is one
JSON object on one line, UTF-8, terminated by `\n`. Stderr is free-form log text.

All paths in messages are relative to the root given in `open`, use `/` separators, and
have no leading `./`. The root itself is the empty string.

## Requests (Lua to index process)

Every request has an integer `id` and a string `op`. Every request gets exactly one
response line carrying the same `id`. A failed request gets `{"id":N,"error":"text"}`.

### open

    {"id":1,"op":"open","root":"/abs/path"}

Drops any earlier root, starts walking `root` in the background and starts watching it
for changes. Responds at once, before the walk ends:

    {"id":1,"ok":true}

The walk indexes every file, directory and symlink under the root, including dotfiles and
gitignored entries, but never anything inside a `.git` directory. Each entry remembers
whether an ignore rule (`.gitignore`, `.ignore`, `.git/info/exclude`, global gitignore)
covers it.

### query

    {"id":2,"op":"query","text":"rea","limit":50,"ignored":false,"kind":"file"}

Ranks indexed entries against `text` and returns the best `limit`, best first.
`ignored: false` leaves out entries covered by an ignore rule. `kind` is `"file"`
(files and symlinks), `"dir"`, or `"any"`. A symlink is reported with `"kind":"link"`. May be sent while the walk is still running;
it ranks what is indexed so far.

    {"id":2,"total":1234,"items":[
      {"path":"docs/README.md","kind":"file","positions":[5,6,7],"git":"M"}
    ]}

`total` is the number of entries that matched before the limit. Entries that match only
through a directory name are counted only when that pass runs (see rule 2). `positions` are byte
offsets into `path` of the matched characters, ascending. `git` is the status code
described under `git`, or absent when clean.

Ranking rules, in priority order:

1. Smart case: an all-lowercase query ignores case; an uppercase letter in the query must
   match exactly.
2. The query is matched against the entry name (last path segment) first. A name match
   always outranks an entry that only matches through its directory names. Directory-name
   matching is used when the query contains `/`, and to fill the remaining places when
   fewer than `limit` names match. It works per path segment: each `/`-separated part of
   the query must match inside one directory name, and the last part inside the entry name.
3. Among name matches: exact name or exact stem (name without its last extension), then
   name prefix, then contiguous substring, then scattered fuzzy match. A leading `.` in
   the name is skipped for this comparison unless the query starts with `.`.
4. Within and across neighbouring tiers, fewer path segments (shallower) is better. Depth
   must be strong enough that for the query `gitig` a root `.gitignore` beats a nested
   one, and for `rea` a root `README.md` beats nested ones.
5. Then the fuzzy score, then shorter path, then byte order of the path.

An empty `text` returns no items.

### list

    {"id":3,"op":"list","dir":"lua/sidetree"}

Reads one directory from disk (not from the index, so it is always current):

    {"id":3,"dir":"lua/sidetree","items":[
      {"name":"init.lua","kind":"file","ignored":false,"git":"M"},
      {"name":"sub","kind":"dir","ignored":false},
      {"name":"link","kind":"link","target_kind":"dir","ignored":false}
    ]}

Items are sorted directories first, then by name, case-insensitive. `.git` itself is
listed (as an ordinary directory entry with `ignored: true`); its contents can be listed
too. `target_kind` is absent for a link whose target is missing. For a directory, `git` is the most significant status of anything beneath it.

### git

    {"id":4,"op":"git"}

    {"id":4,"repo":true,"entries":{"lua/sidetree/init.lua":"M","new.txt":"?"}}

Status of every changed path under the root, as one code each: `M` modified, `A` added
(staged new), `D` deleted, `U` unmerged conflict, `?` untracked. Renames are not
detected: a rename shows as a deleted path plus an added or untracked one. When both a
staged and an unstaged change exist the unstaged one wins. `repo` is false and `entries`
empty when the root is not inside a Git work tree. Ignored files are not reported. A
`git` request sent before the first status has been read is answered once it is ready, so
its response can arrive after responses to later requests.

`query`, `list` and `git` return an error when no `open` has been sent.

### close

    {"id":5,"op":"close"}

Stops the watcher, responds `{"id":5,"ok":true}` and exits with status 0. The process
also exits when stdin reaches end of file.

## Events (index process to Lua)

Events have an `event` field and no `id`.

    {"event":"scan","done":false,"count":12000}
    {"event":"scan","done":true,"count":29313}

Walk progress, at most every 100 ms, and once with `done: true`.

    {"event":"changed","dirs":["lua/sidetree",""]}

The watcher saw entries created, removed or renamed directly inside these directories.
The index is already updated when this is sent. Batched: at most one event per 100 ms.

    {"event":"changed","all":true}

The whole index was rebuilt (an ignore file changed, or a very large batch of changes such
as a branch switch), so any directory listing may be stale.

    {"event":"git"}

Git status has changed since it was last read. Sent once after each `open`, then only
when the status differs, at most once per 300 ms. The Lua side answers with a `git` request when it wants the data.
