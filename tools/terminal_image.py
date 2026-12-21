"""Boot a focused window with the same interpreter and echo as the serial image."""
import argparse
from bundle import BUILD, make_image

if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--shaping", action="store_true")
    shaping = parser.parse_args().shaping
    make_image(BUILD / ("shaped-terminal.img" if shaping else "terminal.img"), {
        "init": "scene-init", "console": "console", "display": "display",
        "shell": "terminal-demo", "scene": "terminal-demo",
        "terminal": "terminal-demo", "reader": "shaped-reader" if shaping else "terminal-reader",
        # The workspace binary is an exact copy of shell. Its selector here
        # enters the ordinary command interpreter without workspace grants.
        "interpreter": "workspace", "echo": "echo",
    }, notices=(BUILD / "shaping-notices.txt").read_bytes() if shaping else None)
