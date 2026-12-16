"""No Python error handler swallows an error silently.

Errors swallowed without a word are how the bioRxiv store sat nearly empty for
two months (2026), and `except: pass` and kin are the commonest problem
AI-written code leaves behind (Liu et al. 2026, "Debt Behind the AI Boom",
arXiv:2603.28592). The R side has the same check (tests/testthat/
test-quiet-errors.R).

A handler is silent when its body only passes, continues, breaks or returns a
constant. Each one must say why that is safe with `# quiet-ok: <reason>` on
the `except` line or the line above. A bare `except:` (which also catches
Ctrl-C and SystemExit) is never allowed.
"""
import ast
import os
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
DIRS = ("agent", "tracker", "deploy")


def _silent(handler):
    for node in handler.body:
        if isinstance(node, (ast.Pass, ast.Continue, ast.Break)):
            continue
        if isinstance(node, ast.Return) and (node.value is None or isinstance(node.value, ast.Constant)):
            continue
        if isinstance(node, ast.Expr) and isinstance(node.value, ast.Constant):
            continue  # a docstring or ...
        return False
    return True


def problems(path):
    with open(path, encoding="utf-8") as fh:
        src = fh.read()
    lines = src.splitlines()
    out = []
    for node in ast.walk(ast.parse(src, filename=path)):
        if not isinstance(node, ast.ExceptHandler):
            continue
        ln = node.lineno
        near = lines[max(0, ln - 2):ln]
        if node.type is None:
            out.append(f"{path}:{ln}: bare except")
        elif _silent(node) and not any("quiet-ok:" in l for l in near):
            out.append(f"{path}:{ln}: {lines[ln - 1].strip()}")
    return out


def python_files():
    # Tracked files only: a working copy may hold scratch scripts of its own.
    import subprocess
    try:
        tracked = subprocess.run(["git", "-C", REPO, "ls-files", *[d + "/*.py" for d in DIRS]],
                                 capture_output=True, text=True, check=True).stdout.split()
    except (OSError, subprocess.CalledProcessError):  # quiet-ok: no git -> walk the folders
        tracked = []
    if tracked:
        for t in tracked:
            if "/tests/" not in "/" + t:
                yield os.path.join(REPO, t)
        return
    for d in DIRS:
        for root, dirs, files in os.walk(os.path.join(REPO, d)):
            dirs[:] = [x for x in dirs if x not in ("tests", "__pycache__") and not x.startswith(".")]
            for f in files:
                if f.endswith(".py"):
                    yield os.path.join(root, f)


class QuietErrors(unittest.TestCase):
    def test_checker(self):
        import tempfile
        with tempfile.NamedTemporaryFile("w", suffix=".py", delete=False) as fh:
            fh.write("try:\n    x()\nexcept ValueError:\n    pass\n"
                     "try:\n    x()\nexcept ValueError:  # quiet-ok: optional\n    pass\n"
                     "try:\n    x()\nexcept ValueError as e:\n    log(e)\n"
                     "try:\n    x()\nexcept:  # quiet-ok: no excuse\n    log()\n")
        self.addCleanup(os.unlink, fh.name)
        found = problems(fh.name)
        self.assertEqual(len(found), 2, found)
        self.assertIn(":3:", found[0] if ":3:" in found[0] else found[1])
        self.assertTrue(any("bare except" in f for f in found))

    def test_no_silent_handlers(self):
        found = [p[len(REPO) + 1:] for f in python_files() for p in problems(f)]
        self.assertEqual(found, [], "These handlers hide failures. Log what failed, or add "
                         "`# quiet-ok: <why it's safe>`:\n" + "\n".join(found))


if __name__ == "__main__":
    unittest.main()
