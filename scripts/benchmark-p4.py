#!/usr/bin/env python3
"""Reproducible P4 comparisons. No synthetic results or cold-cache claims."""
import argparse, concurrent.futures, hashlib, json, os, platform, random, shutil, statistics, subprocess, tempfile, time
from pathlib import Path

def invoke(binary, args, work, allow_degraded=False, rss=True):
    command = [str(binary), *map(str,args)]
    measure = rss and platform.system()=="Linux" and Path("/usr/bin/time").is_file()
    timing = work/"rss.txt"
    if measure:
        command = ["/usr/bin/time","-f","%M","-o",str(timing),*command]
    start=time.perf_counter()
    p=subprocess.run(command,capture_output=True,text=True)
    elapsed=time.perf_counter()-start
    if p.returncode not in ((0,4) if allow_degraded else (0,)):
        raise RuntimeError(f"{args}: exit={p.returncode}: {p.stderr} {p.stdout}")
    peak=None
    if measure:
        peak=int(timing.read_text().strip().splitlines()[-1])
    return {"seconds":elapsed,"rss_kib":peak,"result":json.loads(p.stdout) if p.stdout.strip() else None}

def percentile(values,p):
    ordered=sorted(values)
    return ordered[max(0,(len(ordered)*p+99)//100-1)]

def summarize(values):
    seconds=[x["seconds"] for x in values]
    rss=[x["rss_kib"] for x in values if x["rss_kib"] is not None]
    return {"samples":len(values),"median_seconds":statistics.median(seconds),
            "p95_seconds":percentile(seconds,95),"p99_seconds":percentile(seconds,99),
            "max_rss_kib":max(rss,default=None)}

def version(command):
    try: return subprocess.check_output(command,text=True,stderr=subprocess.DEVNULL).strip()
    except (OSError,subprocess.CalledProcessError): return None

def main():
    p=argparse.ArgumentParser()
    p.add_argument("--bin",default="./zig-out/bin/kokob")
    p.add_argument("--objects",type=int,default=128)
    p.add_argument("--object-kib",type=int,default=64)
    p.add_argument("--rounds",type=int,default=3)
    p.add_argument("--read-repeats",type=int,default=100)
    p.add_argument("--readers",type=int,default=4)
    p.add_argument("--seed",type=int,default=20261212)
    p.add_argument("--filesystem",default="unspecified")
    p.add_argument("--build-mode",default="unspecified")
    p.add_argument("--output",default="p4-benchmark.json")
    args=p.parse_args()
    if not (1<=args.objects<=1024 and 1<=args.object_kib<=4096 and args.rounds>0 and 1<=args.read_repeats<=100000 and 1<=args.readers<=32):
        p.error("invalid workload bounds")
    binary=Path(args.bin).resolve()
    report={"commit":version(["git","rev-parse","HEAD"]),"zig":version(["zig","version"]),
            "os":platform.platform(),"cpu":platform.processor(),"cpu_count":os.cpu_count(),
            "filesystem":args.filesystem,"build_mode":args.build_mode,"seed":args.seed,
            "objects":args.objects,"object_kib":args.object_kib,"rounds":args.rounds,
            "cache_state":"uncontrolled OS cache; reader cache scoped to one process",
            "cases":[]}
    with tempfile.TemporaryDirectory(prefix="kokob-p4-") as tmp:
        work=Path(tmp)
        rng=random.Random(args.seed)
        inputs=[]
        for i in range(min(8,args.objects)):
            path=work/f"input-{i}"
            path.write_bytes(rng.randbytes(args.object_kib*1024))
            inputs.append(path)
        pairs=[part for i in range(args.objects) for part in (f"k{i}",inputs[i%len(inputs)])]
        length=min(4096,args.object_kib*1024)
        expected=hashlib.sha256(inputs[0].read_bytes()[:length]).hexdigest()
        for layout in ("loose","packed"):
            for batch,interval,reuse in ((1,1,0),(1,16,0),(16,1,0),(16,16,0),(16,16,1),(64,0,1)):
                cases=[]
                for r in range(args.rounds):
                    root=work/f"store-{layout}-{batch}-{interval}-{reuse}-{r}"
                    ingest=invoke(binary,["perf",root,"ingest",interval,batch,layout,reuse,*pairs],work)
                    stats=ingest["result"]["runtime"]
                    assert stats["commits"]==(args.objects+batch-1)//batch,stats
                    assert stats["operations"]==args.objects,stats
                    assert stats["checkpoint_failures"]==0,stats
                    # Include explicit checkpoint as a separate cost, after verifying
                    # reopen/read works with the scheduled checkpoint state.
                    verified=invoke(binary,["verify","--json",root],work,allow_degraded=True)
                    vr=verified["result"]
                    assert vr["status"] in ("healthy","degraded"),vr
                    assert not any(vr[k] for k in ("missing_objects","corrupt_objects","unexpected_entries","recovery_required")),vr
                    assert vr["current_references"]==args.objects,vr
                    reads={}
                    for cache,integrity in ((0,"full"),(0,"chunks"),(8,"chunks")):
                        read=invoke(binary,["perf",root,"read",cache,"k0",0,length,args.read_repeats,integrity],work)
                        assert read["result"]["sha256"]==expected,read
                        reads[f"{cache}MiB-{integrity}"]=read
                    start=time.perf_counter()
                    with concurrent.futures.ThreadPoolExecutor(max_workers=args.readers) as pool:
                        concurrent_reads=list(pool.map(lambda _:invoke(binary,["perf",root,"read",8,"k0",0,length,args.read_repeats,"chunks"],work,rss=False),range(args.readers)))
                    concurrent_seconds=time.perf_counter()-start
                    assert all(x["result"]["sha256"]==expected for x in concurrent_reads)
                    checkpoint=invoke(binary,["perf",root,"checkpoint"],work)
                    cases.append({"ingest":ingest,"verify":verified,"read":reads,"concurrent_reader_seconds":concurrent_seconds,
                                  "concurrent_reader_count":args.readers,"concurrent_range_reads_per_second":args.readers*args.read_repeats/concurrent_seconds,
                                  "explicit_checkpoint":checkpoint,"physical_file_bytes":sum(f.stat().st_size for f in root.rglob("*") if f.is_file()),
                                  "ingest_objects_per_second":args.objects/ingest["seconds"]})
                    shutil.rmtree(root)
                report["cases"].append({"layout":layout,"batch":batch,"checkpoint_every":interval,"reuse_wal":bool(reuse),
                                        "ingest_summary":summarize([x["ingest"] for x in cases]),
                                        "read_summary":{k:summarize([x["read"][k] for x in cases]) for k in cases[0]["read"]},
                                        "rounds":cases})
    Path(args.output).write_text(json.dumps(report,indent=2)+"\n")
    print(args.output)
if __name__=="__main__": main()
