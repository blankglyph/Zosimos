"""Both terminals of the desktop as a person sees them, and the question before work in @temporary is lost."""
from test_grid import BANNER, PROMPT

CHECKING = "Checking jobs and flushing storage..."
LOSS = ("A disk is offline. Files in @temporary", "will be lost.")
WORDS = dict(shutdown="Shut down anyway? yes + Enter or Esc> ", reboot="Restart anyway? yes + Enter or Esc> ")
KEPT = "Cancelled. System still on."
CHANGED = ("Files in @temporary have changed.", "System still on. Try again.")
UNREADABLE = "Could not check @temporary. Try again."
BUSY = "Busy. Finish other commands first."
DRAFT = "Recover or discard the draft first."
SAVED = "saved revision {} (volatile)"
MISSING = ("not found", "Check names with ls or collections.")


class Desk:
    """Everything a person sees and types, in one terminal or in both."""

    def __init__(self, g, at=0):
        self.g, self.at, self.n = g, at, 0
        self.panes = [*g.lines] if isinstance(g.lines[0], list) else [g.lines]

    def shows(self, step, **how):
        self.n += 1
        step = f"{self.n:02}-{step}"
        if len(self.panes) == 1:
            self.g.lines = self.panes[0]
            self.g.verify(step, **how)
        else:
            self.g.verify_pair(step, self.at, *self.panes, **how)

    def add(self, *lines):
        self.panes[self.at] = (self.panes[self.at]+[*lines])[-8:]

    def second(self):
        self.g.key("ctrl", "ret")
        self.panes, self.at = [self.panes[0], [BANNER, PROMPT]], 1
        self.shows("second")

    def turn(self):
        self.g.key("ctrl", "bracket_right")
        self.at ^= 1
        self.shows("turn")

    def put(self, text, *out, reader=PROMPT, step=None, **how):
        """Type a line, then expect exactly this answer."""
        self.g.type(text+"\n")
        self.panes[self.at] = [*self.panes[self.at][:-1], self.panes[self.at][-1]+text]
        self.add(*out, reader)
        self.shows(step or text.split()[0], **how)

    def clear(self):
        self.g.type("clear\n")
        self.panes[self.at] = [PROMPT]
        self.shows("clear")

    def asks(self, word):
        self.put(word, CHECKING, *LOSS, reader=WORDS[word], step=word+"-question")

    def says(self, key, *out, echo=""):
        """Answer with one key that is not a yes."""
        self.g.key(*key)
        self.panes[self.at] = [*self.panes[self.at][:-1], self.panes[self.at][-1]+echo]
        self.add(*out, PROMPT)
        self.shows("-".join(key))

    def meanwhile(self, *steps):
        """The other terminal, while this one still shows its question."""
        self.turn()
        for text, *out in steps:
            self.put(text, *out)
        self.turn()

    def fault(self, name="temporary", kind=""):
        """End the service behind a collection. Only the diagnostic build knows these names."""
        self.g.type(f"read @{name}/")
        self.g.key("shift", "3")
        self.g.type(kind+"fault\n")
        self.panes[self.at] = [*self.panes[self.at][:-1], self.panes[self.at][-1]+f"read @{name}/#{kind}fault"]
        self.add("Directory or provider unavailable.", "Use collections, then cd @name.", PROMPT)
        self.shows("fault")

    def restarts(self, text="yes"):
        """This answer restarts Zosimos. Both terminals and everything in @temporary are gone."""
        self.g.type(text+"\n")
        self.panes, self.at = [[BANNER, PROMPT]], 0
        self.g.lines = self.panes[0]
        self.g.verify("boot", timeout=25)
        self.put("read @temporary/one", *MISSING)

    def ends(self, wait, text="yes"):
        self.g.type(text+"\n")
        assert wait(timeout=20) == 0
