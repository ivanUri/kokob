#!/usr/bin/env python3
"""A7 malformed bundle, interrupted import and maintenance gate regressions.
Linux crash cases require a binary built with -Dcrash-hooks=true.
All mutations are confined to fresh temporary test stores.
"""
import argparse,hashlib,json,os,platform,shutil,signal,subprocess,tempfile,time
from pathlib import Path
def main():
    p=argparse.ArgumentParser();p.add_argument("--bin",default="./zig-out/bin/kokob");p.add_argument("--crash",action="store_true");args=p.parse_args()
    binary=str(Path(args.bin).resolve())
    def call(*args,ok=(0,)):
        r=subprocess.run([binary,*map(str,args)],capture_output=True,text=True)
        if ok is None:assert r.returncode!=0,(args,r.stdout)
        else:assert r.returncode in ok,(args,r.returncode,r.stdout,r.stderr)
        return r.stdout
    def inventory(store):
        return json.loads(call("verify","--json",store,ok=(0,4)))
    with tempfile.TemporaryDirectory(prefix="kokob-a7-fault-") as tmp:
        root=Path(tmp);src=root/"source";payload=root/"input";payload.write_bytes(b"immutable payload")
        digest=hashlib.sha256(payload.read_bytes()).hexdigest()
        call("version",src,"namespace","demo")
        call("version",src,"put","demo","item",payload)
        bundle=root/"bundle";call("version",src,"export",bundle)
        call("format","bundle",bundle)
        for kind in ("short-journal","bad-journal","missing-blob","wrong-blob"):
            copy=root/kind;shutil.copytree(bundle,copy)
            journal=copy/"versions.kovj";blob=copy/(digest+".blob")
            if kind=="short-journal":journal.write_bytes(journal.read_bytes()[:12])
            elif kind=="bad-journal":
                data=bytearray(journal.read_bytes());data[-1]^=1;journal.write_bytes(data)
            elif kind=="missing-blob":blob.unlink()
            else:blob.write_bytes(b"wrong")
            call("format","bundle",copy,ok=None)
            dest=root/("dest-"+kind);call("init",dest)
            call("version",dest,"import",copy,ok=None)
            assert inventory(dest)["version_revisions"]==0
        good=root/"good";call("version",good,"import",bundle)
        assert inventory(good)["version_revisions"]==1
        # Rooted corruption must block a destructive operation.
        store=root/"maintenance";call("put","item",payload,store)
        proof=json.loads(call("maintenance",store,"gc"))["token"]
        if not isinstance(proof,str):proof=bytes(proof).decode()
        path=store/"objects"/digest[:2]/digest;path.write_bytes(b"damaged")
        call("maintenance",store,"gc","--apply",proof,ok=None)
        assert path.read_bytes()==b"damaged"
        if args.crash:
            if platform.system()!="Linux":raise RuntimeError("Linux crash hooks required")
            for boundary in ("wal-begin","wal-operations","wal-commit-written","wal-committed","catalog-published"):
                dest=root/("crash-"+boundary);call("init",dest)
                logfile=root/"child.log"
                with logfile.open("wb") as log:
                    child=subprocess.Popen([binary,"version",str(dest),"import",str(bundle)],stdout=log,stderr=log,env={**os.environ,"KOKOB_CRASH_BOUNDARY":boundary})
                    try:
                        stopped=False
                        for _ in range(500):
                            if child.poll() is not None:raise RuntimeError(logfile.read_text())
                            status=Path(f"/proc/{child.pid}/status").read_text()
                            if f"KOKOB_BOUNDARY:{boundary}" in logfile.read_text() and any(line.startswith("State:") and "T" in line.split()[1] for line in status.splitlines()):
                                stopped=True;break
                            time.sleep(.02)
                        assert stopped,boundary
                        child.kill();assert child.wait()==-signal.SIGKILL
                    finally:
                        if child.poll() is None:child.kill();child.wait()
                call("init",dest)
                report=inventory(dest);n=report["version_revisions"]
                assert n in (0,1),report
                if boundary in ("wal-committed","catalog-published"):assert n==1,report
                if boundary in ("wal-begin","wal-operations"):assert n==0,report
                if n==1:
                    output=root/"out";call("version",dest,"get","demo","item",output);assert output.read_bytes()==payload.read_bytes()
                else:
                    call("version",dest,"import",bundle);assert inventory(dest)["version_revisions"]==1
    print("PASS A7 bundle and maintenance regressions")
if __name__=="__main__":main()
