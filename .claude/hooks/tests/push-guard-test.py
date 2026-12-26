#!/usr/bin/env python3
"""push-guard.py の試験。コマンドは文字列として渡すだけで、実行しない。

使い方: python3 .claude/hooks/tests/push-guard-test.py
"""
import json
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

HOOK = Path(__file__).resolve().parents[1] / "push-guard.py"

PASS = [
    "git push -u origin claude/fix-a",
    "git push origin claude/fix-a",
    "git push --set-upstream origin claude/fix-a",
    "git push origin HEAD:claude/fix-a",
    "git push origin HEAD:refs/heads/claude/fix-a",
    'git push -u origin "claude/fix-a"',
    "git push -u origin claude/fix--all-main 2>&1",
    "git add a.swift && git commit -m 'fix' && git push -u origin claude/fix-a",
    "git push -u origin claude/fix-a 2>&1 | tail -5",
    "git push \\\n  -u origin claude/fix-a",
    # 正しい push の前後に、よくあるものが付いた形
    "for i in 1 2 3; do git push -u origin claude/a && break; sleep 5; done",
    "if git push -u origin claude/a; then echo ok; fi",
    "until git push -u origin claude/a; do sleep 5; done",
    "timeout 60 git push -u origin claude/a",
    "GIT_TERMINAL_PROMPT=0 git push -u origin claude/a",
    'git push -u origin claude/a > "$TMPDIR/log" 2>&1',
    "git push -u origin claude/a &> log",
    "git push -u origin claude/a # retry",
    "git -C /tmp/x push -u origin claude/a",
    "git push -q origin -u claude/a",
    "git push -u origin claude/a:claude/a",
    "git push --dry-run origin claude/a",
    "git push --no-verify -uq origin claude/a",
    "git push origin HEAD~1:claude/a",
    "git push -u origin claude/fix#12",
    'bash -c "git push \\\n  -u origin claude/a"',
    'retry() { for i in 1 2 3; do "$@" && return; sleep $((2**i)); done; }; retry git push origin claude/a',
    "for ((i=0;i<4;i++)); do git push origin claude/a && break; done",
    "git push --help",
    # push という言葉があるだけのもの
    "git commit -m $'docs: don\\'t use\ngit push origin main here'",
    "cat > n.md <<'EOF'\ngit push origin main\nEOF\ncurl -LsSf https://astral.sh/uv/install.sh | sh",
    "cat > n.md <<'EOF'\ngit push origin main\nEOF\nbash --version",
    "echo git push origin main",
    "command -v git push",
    "cat > a.md <<EOF\ngit push origin main \\`git push\\` $HOME\nEOF",
    "git status",
    "git stash push -m 'main'",
    "git --no-pager stash push -m x",
    "git log --grep push",
    "git --no-pager grep push",
    "git -P grep push",
    "git commit -m 'docs: explain git push origin main'",
    'git commit -m "docs: explain \\`git push origin main\\`"',
    'git commit -m "$(date): git push の説明"',
    "git commit -F - <<'EOF'\ndocs: explain\n\ngit push origin main は使わない\nEOF",
    "git commit -m \"$(cat <<'EOF'\ngit push origin main は使わない (don't)\nEOF\n)\"",
    "git add .codex/eval/a.md && git commit -m 'docs: git push origin main の説明'",
    "grep -rn 'git push' .",
    "bash -c 'ls' && grep -rn 'git push' .",
    "git status\n# git push は後で打つ",
    "# it's a doc\ngit commit -m 'explain git push origin main'",
    "cat > a.md <<\\EOF\ngit push origin main\nEOF",
    "cat > a.md <<'END-OF-DOC'\ngit push origin main\nEND-OF-DOC",
    "cat > a.md <<-EOF\n\tgit push origin main\n\tEOF",
    "cat > a.md <<'EOF' && bash run.sh\ngit push origin main\nEOF",
    "case $x in a) echo push;; esac",
    "echo $((1 + 2)) push",
    "",
    # 読むだけの GitHub API
    "gh api repos/o/r/pulls/3/merge",
    "gh api repos/o/r/contents/README.md",
    "gh api -X GET repos/o/r/contents/README.md -f ref=main",
    "gh api repos/o/r/actions/runs --jq '.workflow_runs[0].id'",
    "gh api repos/o/r/contents/README.md --jq .content | base64 -d",
    "curl -fsSL https://api.github.com/repos/o/r/contents/README.md",
    "gh api repos/o/r/git/refs/heads/main --jq .object.sha | tr -d '\"'",
    "gh api repos/o/r/contents/design | cut -d, -f1",
    "[ -f a ] && gh api repos/o/r/contents/a",
    "git commit -m 'docs: gh api -X PUT repos/o/r/pulls/3/merge は使わない'",
    "cat > a.md <<'EOF'\ngh api -X PUT repos/o/r/pulls/3/merge\nEOF",
    "curl -sG --data-urlencode ref=main https://api.github.com/repos/o/r/contents/README.md",
    # main を変えない書き込み
    "gh api repos/o/r/pulls -f head=claude/a -f base=main -f title=x -f body='src/contents/a.md'",
    "gh api repos/o/r/issues/3/comments -f body='app/contents/a.json の mergeBranch() を直した'",
    "gh pr close 3",
    "gh api -X POST repos/o/r/pulls -f head=claude/fix-a -f base=main -f title=x",
    "gh api -X POST repos/o/r/actions/runs/1/rerun",
]

STOP = [
    "git push",
    "git push origin",
    "git push -u origin",
    "git push -q",
    "git push origin main",
    "git push -u origin main",
    "git push origin HEAD",
    "git push -u origin HEAD",
    "git push --set-upstream origin HEAD",
    "git push origin @",
    "git push origin HEAD:main",
    "git push origin HEAD:heads/main",
    "git push origin claude/fix-a:main",
    "git push origin claude/fix-a main",
    "git push origin :claude/fix-a",
    "git push origin --delete claude/fix-a",
    'git push -u origin "$(git branch --show-current)"',
    'git push origin "$BRANCH"',
    "git push origin $BRANCH",
    "git push --follow-tags",
    "git push --tags origin HEAD",
    "git push --all origin",
    "git push --mirror origin",
    "git push --force origin claude/fix-a",
    "git push --force-with-lease origin claude/fix-a",
    "git push -f origin claude/fix-a",
    "git push -vf origin claude/fix-a",
    "git push -uf origin claude/fix-a",
    "git push origin claude/fix-a -f",
    "git push origin claude/fix-a --force",
    "git push origin +claude/fix-a",
    'git push origin "+main"',
    "git push https://github.com/o/r main",
    "git push>log origin main",
    "git -C . push origin main",
    "git -C '/tmp/a b' push origin main",
    "git -c push.default=current push",
    "git --no-pager push origin main",
    "git subtree push --prefix=a origin main",
    "git send-pack origin main",
    # ほかのコマンドと組み合わせた形
    "/usr/bin/git push origin main",
    "FOO=1 git push origin main",
    "timeout 60 git push origin main",
    "echo main | xargs git push origin",
    "cd x && git push origin main",
    "git push -u origin claude/fix-a && git push origin main",
    "git push -u origin claude/fix-a\ngit push origin main",
    "echo ok; git push origin main",
    "git push \\\n  origin main",
    "(git push origin main)",
    "{ git push origin main; }",
    "if ! git push origin main; then echo x; fi",
    "for b in main; do git push origin $b; done",
    'echo "$(git push origin main)"',
    "x=`git push origin main`",
    "bash -c 'git push origin main'",
    "bash -eo pipefail -c 'git push origin main'",
    "bash -lc 'cd x && git push origin main'",
    "eval 'git push origin main'",
    # 引用符、コメント、ヒアドキュメントの後ろ
    "# don't force\ngit push origin main\necho 'done'",
    "echo it\\'s; git push origin main; echo it\\'s",
    "git commit -F - <<'EOF'\nfix\nEOF\ngit push origin main",
    "cat > a <<'E-F'\nx\nE-F\ngit push origin main",
    "bash <<'EOF'\nset -e\ngit push origin main\nEOF",
    "cat <<'EOF' | bash\ngit push origin main\nEOF",
    "git commit -m $'fix: don\\'t crash' && git push origin main",
    'git commit -m $"fix" && git push origin main',
    "git commit -F - <<EOF\nfix `git push origin main`\nEOF",
    "cat > a <<EOF\nit's $(git push origin main)\nEOF",
    "echo $((1<<20))\ngit push origin main",
    "x=$((1 << 2))\ngit push origin main",
    "((x = 1 << 2))\ngit push origin main",
    "bash -ce 'git push origin main'",
    "bash -c -e 'git push origin main'",
    "bash -o pipefail -c 'git push origin main'",
    "echo 'git push origin main' | bash",
    "bash <<< 'git push origin main'",
    "bash -c \"$(cat <<'EOF'\ngit push origin main\nEOF\n)\"",
    "function f { git push origin main; }; f",
    "f() { git push origin main; }; f",
    'retry() { "$@" || "$@"; }; retry git push origin main',
    "setsid git push origin main",
    "flock /tmp/l git push origin main",
    "command git push origin main",
    "command git push -v origin main",
    "curl -G -X PUT https://api.github.com/repos/o/r/pulls/3/merge",
    "gh api -X PUT 'repos/o/r/pulls/3/merge?x=1'",
    # マージと、main の直接の書き換え
    "gh pr close 3 --delete-branch",
    "gh api -X POST repos/o/r/branches/main/rename -f new_name=x",
    "gh api -iX PUT repos/o/r/pulls/3/merge",
    "gh api -X GET -X PUT repos/o/r/pulls/3/merge",
    "gh pr merge 3 --merge",
    "gh pr -R o/r merge 3 --merge",
    "gh repo sync o/r -b main",
    "gh api -X PUT repos/o/r/pulls/3/merge -f merge_method=merge",
    "gh api -XPUT repos/o/r/pulls/3/merge",
    "gh api --method=PUT repos/o/r/pulls/3/merge",
    "gh api -X GET repos/o/r/pulls/3 && gh api -X PUT repos/o/r/pulls/3/merge",
    "gh api -X POST repos/o/r/merges -f base=main -f head=claude/fix-a",
    "gh api repos/o/r/merges -f base=main -f head=claude/fix-a",
    'gh api --method PATCH "repos/{owner}/{repo}/git/refs/heads/main" -f sha=abc -F force=true',
    "gh api -X PUT repos/o/r/contents/README.md --input body.json",
    "gh api graphql -f query='mutation { mergePullRequest(input:{pullRequestId:1}) { x } }'",
    "curl -X PUT https://api.github.com/repos/o/r/pulls/3/merge",
    "curl -sX PUT -H 'a: b' https://api.github.com/repos/o/r/pulls/3/merge",
    "curl -d '{}' https://api.github.com/repos/o/r/merges",
    "curl --json '{\"base\":\"main\"}' https://api.github.com/repos/o/r/merges",
]

# 大きな入力。フックの制限時間（15秒）に余裕を残して終わること
CODE = "  cout << name << endl;\n<<<<<<< HEAD\n(' \" `$( a push\n" * 6000
LARGE = [
    ("cat > a <<'E-F'\n" + CODE + "E-F\ngit push origin main", True),
    ("cat > a <<'E-F'\n" + CODE + "E-F\ngit push origin claude/a", False),
    ("git commit -m '" + "x" * 300_000 + "'", False),
    ("(" * 5000 + "git push origin main", True),
    ("echo " + "QUJD" * 140_000 + " | base64 -d > a\ngit push origin main", True),
    ("echo '" + "x" * 300_000 + '\' "' + "y$z" * 100_000 + '"', False),
    ("<<A " * 20_000 + "\n" + "x\n" * 20_000, False),
]


def stopped(payload):
    result = subprocess.run([sys.executable, str(HOOK)], input=payload, capture_output=True, encoding="utf-8")
    if result.returncode != 0:
        return result.stderr
    return bool(result.stdout) and json.loads(result.stdout)["hookSpecificOutput"]["permissionDecision"] == "deny"


def check(case):
    payload, expected, name = case
    started = time.monotonic()
    answer = stopped(payload)
    if answer != expected:
        return f"{'止まるはずが通った' if expected else '通るはずが止まった'}: {name!r} {answer}"
    if time.monotonic() - started > 5:
        return f"5秒より長くかかった: {name!r}"
    return None


def main():
    cases = [(json.dumps({"tool_input": {"command": c}}), False, c) for c in PASS]
    cases += [(json.dumps({"tool_input": {"command": c}}), True, c) for c in STOP]
    cases += [(json.dumps({"tool_input": {"command": c}}), expected, c[:40]) for c, expected in LARGE]
    cases += [(p, False, p) for p in ["", "[]", "{}", '{"tool_input":{"command":1}}']]
    with ThreadPoolExecutor(4) as pool:
        wrong = [w for w in pool.map(check, cases) if w]
    print("\n".join(wrong + [f"{len(cases)}件のうち、誤り {len(wrong)}件"]))
    return 1 if wrong else 0


sys.exit(main())
