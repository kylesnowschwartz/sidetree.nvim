"""End-to-end checks of the sidetree index process against real directories.

    python3 tests/index/e2e.py big /path/to/a/large/repo   queries, list and git, with timings
    python3 tests/index/e2e.py watch                       create, rename and delete in a scratch dir
    python3 tests/index/e2e.py bad                         malformed input keeps the process alive
    python3 tests/index/e2e.py during /path/to/a/large/repo  queries sent while the walk runs
    python3 tests/index/e2e.py git                         git codes compared with the git command
    python3 tests/index/e2e.py churn                       steady writes do not flood Git status reads
    python3 tests/index/e2e.py nested                      a nested repository's .git stays out
    python3 tests/index/e2e.py gitdir                      git marks follow commits from a subdirectory and a linked work tree
"""
import os
import shutil
import subprocess
import sys
import tempfile
import time

from client import Index


def scan_done(event):
    return event.get("event") == "scan" and event.get("done")


def big(root):
    index = Index()
    started = time.perf_counter()
    _, opened = index.request("open", root=root)
    assert opened == {"id": 1, "ok": True}, opened
    done = index.wait_event(scan_done, timeout=120)
    print(f"scan done: {done['count']} entries, {time.perf_counter() - started:.2f} s after open")
    for text in ["r", "rea", "gitig", "claude", "keymaps"]:
        took, response = index.request("query", text=text, limit=50, ignored=False, kind="file")
        top = [item["path"] for item in response["items"][:3]]
        print(f"query {text!r}: {took * 1000:.2f} ms round trip, total {response['total']}, top 3 {top}")
        if text == "gitig":
            assert top[0] == ".gitignore", top
    took, response = index.request("query", text="rea", limit=50, ignored=True, kind="any")
    print(f"query 'rea' with ignored entries: {took * 1000:.2f} ms, total {response['total']}")
    took, listing = index.request("list", dir="")
    names = [(item["name"], item["kind"], item["ignored"], item.get("git")) for item in listing["items"]]
    print(f"list root: {took * 1000:.2f} ms, {len(names)} items, first 6 {names[:6]}")
    took, status = index.request("git", timeout=120)
    entries = status["entries"]
    print(f"git: {took * 1000:.2f} ms, repo {status['repo']}, {len(entries)} changed, first 5 {list(entries.items())[:5]}")
    response, code = index.close()
    print(f"close: {response}, exit status {code}")


def watch():
    root = os.path.realpath(tempfile.mkdtemp(prefix="sidetree-watch-"))
    try:
        os.makedirs(os.path.join(root, "a", "nested"))
        open(os.path.join(root, "a", "nested", "keep.txt"), "w").close()
        index = Index()
        index.request("open", root=root)
        index.wait_event(scan_done)
        time.sleep(0.5)

        def changed(event):
            return event.get("event") == "changed"

        def paths(text):
            _, response = index.request("query", text=text, limit=10, ignored=True, kind="any")
            return [item["path"] for item in response["items"]]

        old = os.path.join(root, "a", "nested", "firstname.txt")
        new = os.path.join(root, "a", "nested", "secondname.txt")
        open(old, "w").close()
        print("create ->", index.wait_event(changed, timeout=5), "| query firstname:", paths("firstname"))
        os.rename(old, new)
        print("rename ->", index.wait_event(changed, timeout=5))
        print("  query secondname:", paths("secondname"), "| query firstname:", paths("firstname"))
        assert paths("secondname") == ["a/nested/secondname.txt"] and paths("firstname") == []
        os.remove(new)
        print("delete ->", index.wait_event(changed, timeout=5), "| query secondname:", paths("secondname"))
        assert paths("secondname") == []
        os.makedirs(os.path.join(root, "a", "tree", "deep"))
        open(os.path.join(root, "a", "tree", "deep", "leaf.txt"), "w").close()
        print("new directory tree ->", index.wait_event(changed, timeout=5))
        time.sleep(0.3)
        print("  query leaf:", paths("leaf"))
        shutil.rmtree(os.path.join(root, "a", "tree"))
        print("tree removed ->", index.wait_event(changed, timeout=5), "| query leaf:", paths("leaf"))
        def visible(text):
            _, response = index.request("query", text=text, limit=10, ignored=False, kind="any")
            return [item["path"] for item in response["items"]]

        print("before the ignore rule, query keep (ignored: false):", visible("keep"))
        with open(os.path.join(root, ".ignore"), "w") as handle:
            handle.write("keep.txt\n")
        print("ignore file written ->", index.wait_event(lambda e: e == {"event": "changed", "all": True}, timeout=5))
        print("  query keep (ignored: false):", visible("keep"), "| (ignored: true):", paths("keep"))
        assert visible("keep") == [] and paths("keep") == ["a/nested/keep.txt"]
        index.process.stdin.close()
        print("end of input -> exit status", index.process.wait(timeout=5))
    finally:
        shutil.rmtree(root, ignore_errors=True)


def bad():
    index = Index()
    index.send_raw("this is not json")
    print("garbage line ->", index.wait_response(0)[1])
    index.send_raw('{"id":7,"op":"frobnicate"}')
    print("unknown op   ->", index.wait_response(7)[1])
    index.send_raw('{"id":8,"op":"query"}')
    print("missing text ->", index.wait_response(8)[1])
    index.send_raw('[1,2,3]')
    print("not an object ->", index.wait_response(0)[1])
    index.next_id = 20
    print("query before open ->", index.request("query", text="a", limit=5)[1])
    root = os.path.dirname(os.path.abspath(__file__))
    print("open ->", index.request("open", root=root)[1])
    index.wait_event(scan_done)
    print("query after bad input ->", index.request("query", text="e2e", limit=5, kind="file")[1])
    print("close:", index.close())


def during(root):
    index = Index()
    index.request("open", root=root)
    worst = 0.0
    for round_number in range(40):
        took, response = index.request("query", text="rea", limit=20, ignored=False, kind="file")
        worst = max(worst, took)
        scans = [e for e in index.events if e.get("event") == "scan"]
        finished = any(e["done"] for e in scans)
        if round_number % 8 == 0 or finished:
            count = scans[-1]["count"] if scans else 0
            print(f"query during walk: {took * 1000:.2f} ms, total {response['total']}, last scan count {count}, done {finished}")
        if finished:
            break
        time.sleep(0.05)
    print(f"slowest query round trip while walking: {worst * 1000:.2f} ms")
    index.close()


def git():
    root = os.path.realpath(tempfile.mkdtemp(prefix="sidetree-git-"))

    def run(*args):
        subprocess.run(["git", "-C", root, *args], check=True, capture_output=True)

    def write(name, text):
        os.makedirs(os.path.dirname(os.path.join(root, name)) or root, exist_ok=True)
        with open(os.path.join(root, name), "w") as handle:
            handle.write(text)

    try:
        run("init", "-q", "-b", "main")
        run("config", "user.email", "test@example.invalid")
        run("config", "user.name", "Test")
        for name in ["kept.txt", "edited.txt", "staged.txt", "removed.txt", "sub/both.txt", "sub/fight.txt"]:
            write(name, "one\n")
        write(".gitignore", "*.log\n")
        run("add", "-A")
        run("commit", "-q", "-m", "first")
        run("checkout", "-q", "-b", "other")
        write("sub/fight.txt", "theirs\n")
        run("commit", "-q", "-am", "theirs")
        run("checkout", "-q", "main")
        write("sub/fight.txt", "ours\n")
        run("commit", "-q", "-am", "ours")
        subprocess.run(["git", "-C", root, "merge", "other"], capture_output=True)
        write("edited.txt", "two\n")
        write("staged.txt", "two\n")
        run("add", "staged.txt")
        write("sub/both.txt", "two\n")
        run("add", "sub/both.txt")
        write("sub/both.txt", "three\n")
        os.remove(os.path.join(root, "removed.txt"))
        write("added.txt", "new\n")
        run("add", "added.txt")
        write("fresh.txt", "new\n")
        write("noise.log", "ignored\n")
        porcelain = subprocess.run(
            ["git", "-C", root, "status", "--porcelain=v1"], capture_output=True, text=True
        ).stdout
        print("git status --porcelain=v1:")
        print("  " + porcelain.strip().replace("\n", "\n  "))
        index = Index()
        index.request("open", root=root)
        index.wait_event(scan_done)
        _, status = index.request("git")
        print("git response:", status)
        expected = {
            "added.txt": "A", "edited.txt": "M", "fresh.txt": "?", "removed.txt": "D",
            "staged.txt": "M", "sub/both.txt": "M", "sub/fight.txt": "U",
        }
        assert status == {"id": status["id"], "repo": True, "entries": expected}, status
        _, listing = index.request("list", dir="")
        print("list root:", [(i["name"], i.get("git")) for i in listing["items"]])
        assert ("sub", "U") in [(i["name"], i.get("git")) for i in listing["items"]]
        index.events.clear()
        run("checkout", "-q", "--", "edited.txt")
        print("after git checkout of edited.txt ->", index.wait_event(lambda e: e.get("event") == "git", timeout=5))
        _, status = index.request("git")
        assert "edited.txt" not in status["entries"], status
        print("edited.txt now clean:", "edited.txt" not in status["entries"])
        index.close()
        outside = Index()
        plain = os.path.realpath(tempfile.mkdtemp(prefix="sidetree-plain-"))
        outside.request("open", root=plain)
        print("outside a work tree:", outside.request("git")[1])
        outside.close()
        shutil.rmtree(plain, ignore_errors=True)
    finally:
        shutil.rmtree(root, ignore_errors=True)


def git_at(root, *args):
    subprocess.run(["git", "-C", root, *args], check=True, capture_output=True)


def new_repo(prefix):
    root = os.path.realpath(tempfile.mkdtemp(prefix=prefix))
    git_at(root, "init", "-q", "-b", "main")
    git_at(root, "config", "user.email", "test@example.invalid")
    git_at(root, "config", "user.name", "Test")
    return root


def churn():
    root = new_repo("sidetree-churn-")
    try:
        os.makedirs(os.path.join(root, "logs"))
        with open(os.path.join(root, ".gitignore"), "w") as handle:
            handle.write("logs/\n*.tmp\n")
        for name in ["tracked.txt", "logs/dev.log", "scratch.tmp"]:
            open(os.path.join(root, name), "w").close()
        git_at(root, "add", "-A")
        git_at(root, "commit", "-q", "-m", "first")

        def reads_while_appending(names):
            with tempfile.TemporaryFile(mode="w+") as log:
                index = Index(log=log)
                index.request("open", root=root)
                index.wait_event(scan_done)
                time.sleep(1.0)
                before = log.seek(0) or log.read().count("read Git status")
                for round_number in range(150):
                    for name in names:
                        with open(os.path.join(root, name), "a") as handle:
                            handle.write("line\n")
                    time.sleep(0.02)
                time.sleep(0.6)
                after = log.seek(0) or log.read().count("read Git status")
                index.close()
                return after - before

        ignored = reads_while_appending(["logs/dev.log", "scratch.tmp"])
        print(f"3 s of appends to ignored files every 20 ms: {ignored} Git status reads")
        assert ignored == 0, ignored
        tracked = reads_while_appending(["tracked.txt"])
        print(f"3 s of appends to a tracked file every 20 ms: {tracked} Git status reads")
        assert 1 <= tracked <= 13, tracked
    finally:
        shutil.rmtree(root, ignore_errors=True)


def nested():
    root = new_repo("sidetree-nested-")
    try:
        inner = os.path.join(root, "vendor", "lib")
        os.makedirs(inner)
        git_at(inner, "init", "-q", "-b", "main")
        open(os.path.join(inner, "old.c"), "w").close()
        index = Index()
        index.request("open", root=root)
        index.wait_event(scan_done)
        time.sleep(0.5)
        open(os.path.join(inner, "new.c"), "w").close()
        print("file created in the nested repository ->", index.wait_event(lambda e: e.get("event") == "changed", timeout=5))
        time.sleep(0.3)
        _, found = index.request("query", text="new", limit=10, ignored=True, kind="any")
        print("query new:", [item["path"] for item in found["items"]])
        for text in ["HEAD", "config", "git/"]:
            _, response = index.request("query", text=text, limit=50, ignored=True, kind="any")
            inside = [item["path"] for item in response["items"] if ".git/" in item["path"] or item["path"].endswith(".git")]
            print(f"query {text!r} with ignored entries: {len(inside)} results under a .git directory")
            assert inside == [], inside
        index.close()
    finally:
        shutil.rmtree(root, ignore_errors=True)


def gitdir():
    repo = new_repo("sidetree-gitdir-")
    tree = repo + "-linked"
    try:
        os.makedirs(os.path.join(repo, "src"))
        with open(os.path.join(repo, "src", "a.txt"), "w") as handle:
            handle.write("one\n")
        git_at(repo, "add", "-A")
        git_at(repo, "commit", "-q", "-m", "first")
        git_at(repo, "worktree", "add", "-q", "-b", "side", tree)

        def commit_clears_mark(root, work_tree, file_rel, label):
            index = Index()
            index.request("open", root=root)
            index.wait_event(scan_done)
            index.wait_event(lambda e: e.get("event") == "git", timeout=5)
            time.sleep(0.5)
            with open(os.path.join(root, file_rel), "a") as handle:
                handle.write("two\n")
            index.wait_event(lambda e: e.get("event") == "git", timeout=5)
            _, status = index.request("git")
            print(f"{label}: after the edit {status['entries']}")
            assert status["entries"] == {file_rel: "M"}, status
            index.events.clear()
            git_at(work_tree, "commit", "-q", "-am", "x")
            print(f"{label}: after git commit ->", index.wait_event(lambda e: e.get("event") == "git", timeout=5))
            _, status = index.request("git")
            print(f"{label}: git request now {status['entries']}")
            assert status["entries"] == {}, status
            index.close()

        commit_clears_mark(os.path.join(repo, "src"), repo, "a.txt", "root is a subdirectory")
        commit_clears_mark(tree, tree, "src/a.txt", "root is a linked work tree")
    finally:
        shutil.rmtree(repo, ignore_errors=True)
        shutil.rmtree(tree, ignore_errors=True)


if __name__ == "__main__":
    mode = sys.argv[1] if len(sys.argv) > 1 else ""
    if mode == "big":
        big(sys.argv[2])
    elif mode == "watch":
        watch()
    elif mode == "bad":
        bad()
    elif mode == "during":
        during(sys.argv[2])
    elif mode == "git":
        git()
    elif mode == "churn":
        churn()
    elif mode == "nested":
        nested()
    elif mode == "gitdir":
        gitdir()
    else:
        sys.exit(__doc__)
