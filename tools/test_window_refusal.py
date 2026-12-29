"""Only a completely verified build on the final selection warrants 'Needs ABI'."""
from pathlib import Path
import tempfile

from bundle import BUILD
from fixture_io import copy_image
from mvp_vm import FUNCTIONAL, select_profile
from test_boot import symbols
from test_registration_abi import foreign_copy
from test_registration_versions import visit, DISK
from test_tasks import LEFT, RIGHT, scene
from test_window_app import register, registration, workspace
from test_window_owners import capture, settled, stable
from test_window_scene import drafts, panel
from volume import Volume


def main():
    if not __debug__:
        raise SystemExit("Run without -O")
    select_profile(FUNCTIONAL)
    one=(BUILD/"field.pkg").read_bytes()
    with workspace({"one":one}) as base:
        with visit(base,"install-refusal") as g:
            register(g,one)
        original=registration(base,one)
        for abi,coherent in ((21,True),(23,True),(23,False)):
            with tempfile.TemporaryDirectory(dir=base) as tmp:
                folder=Path(tmp)
                for name in (DISK,"boot.img"):
                    copy_image(base/name,folder/name)
                v=foreign_copy(Volume(folder/DISK),original,one,abi,coherent=coherent)
                frozen=v.path.read_bytes()
                kernel=symbols(folder,"kernel")
                with visit(folder,f"refuse-{abi}-{coherent}") as g:
                    lines=drafts(g)
                    before=capture(g,folder,kernel,"before",ready=settled)
                    g.key("f5")
                    panel(g,"ready","Open app (Esc back): ")
                    g.type("field\n")
                    label=(f"Needs ABI {abi}.  Choose a build for ABI 22." if coherent else
                           "App failed verification. Check apps.")
                    panel(g,"diagnosis",label)
                    g.key("esc")
                    scene(g,"preserved",lines,[LEFT,RIGHT],None)
                    assert stable(before)==stable(capture(g,folder,kernel,"after",ready=settled))
                    g.key("ctrl","bracket_right")
                    scene(g,"right",lines,[LEFT,RIGHT],1)
                    g.key("ret")
                    lines[1].extend(["right","zosimos> "])
                    scene(g,"progress",lines,[LEFT,RIGHT],1)
                assert v.path.read_bytes()==frozen
                print("PASS window refused",abi,coherent,label,flush=True)
        assert registration(base,one)==original


if __name__=="__main__":
    main()
