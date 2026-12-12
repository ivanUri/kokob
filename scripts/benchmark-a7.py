#!/usr/bin/env python3
"""A7 isolated experiments: Python prototype costs, not KokoB production benchmarks."""
import argparse,bisect,hashlib,json,os,platform,random,statistics,subprocess,tempfile,time,tracemalloc
from pathlib import Path

def timed(fn):
    start=time.perf_counter_ns(); result=fn(); return result,time.perf_counter_ns()-start

def summary(ns):
    ordered=sorted(ns)
    return {"samples":len(ns),"median_ns":statistics.median(ns),"p95_ns":ordered[(95*len(ns)+99)//100-1],"p99_ns":ordered[(99*len(ns)+99)//100-1]}

def index_cases(rows,queries):
    result=[]
    for mode in ("hash","sorted","lsm-prototype"):
        tracemalloc.start()
        def build():
            if mode=="hash":return dict(rows)
            if mode=="sorted":return sorted(rows)
            # Immutable sorted runs, newest-first lookup; no compaction/WAL.
            return [sorted(rows[i:i+1024]) for i in range(0,len(rows),1024)]
        index,build_ns=timed(build)
        _,peak=tracemalloc.get_traced_memory();tracemalloc.stop()
        def lookup(key):
            if mode=="hash":return index.get(key)
            runs=[index] if mode=="sorted" else reversed(index)
            for run in runs:
                i=bisect.bisect_left(run,(key,-1))
                if i<len(run) and run[i][0]==key:return run[i][1]
            return None
        samples=[]
        for key,expected in queries:
            actual,ns=timed(lambda:lookup(key))
            assert actual==expected
            samples.append(ns)
        result.append({"mode":mode,"build_ns":build_ns,"python_peak_traced_bytes":peak,"lookup":summary(samples)})
    return result

def layouts(root,records,order):
    results=[]
    for group in (len(records),max(1,64)):
        folder=root/f"layout-{group}";folder.mkdir()
        locators=[];files=[]
        def write():
            for i in range(0,len(records),group):
                path=folder/f"{i}.bin";files.append(path)
                with path.open("wb") as f:
                    for payload in records[i:i+group]:
                        locators.append((path,f.tell(),len(payload)))
                        f.write(payload)
                    f.flush();os.fsync(f.fileno())
        _,write_ns=timed(write)
        samples=[]
        for index in order:
            path,offset,size=locators[index]
            def read():
                with path.open("rb") as f:f.seek(offset);return f.read(size)
            actual,ns=timed(read);assert actual==records[index];samples.append(ns)
        results.append({"records_per_file":group,"file_count":len(files),"file_bytes":sum(p.stat().st_size for p in files),"write_ns":write_ns,"random_read":summary(samples)})
    return results

def run_cli(binary,args,expected=(0,)):
    proc,ns=timed(lambda:subprocess.run([str(binary),*map(str,args)],capture_output=True,text=True))
    if proc.returncode not in expected:raise RuntimeError(f"{args}: {proc.returncode} {proc.stderr}")
    return proc.stdout,ns

def replay_cases(binary,root,counts,rounds):
    store=root/"replay-store";out=[];created=0
    for count in sorted(set(counts)):
        for i in range(created,count):run_cli(binary,["version",store,"namespace",f"ns{i:08d}"])
        created=count;samples=[];counters=None
        for _ in range(rounds):
            raw,elapsed=run_cli(binary,["perf",store,"replay"])
            counters=json.loads(raw);assert counters["version_namespaces"]==count,counters
            samples.append(elapsed)
        out.append({"events":count,"open_session":summary(samples),"last_counters":counters})
    return out

def main():
    p=argparse.ArgumentParser()
    p.add_argument("--entries",type=int,default=10000)
    p.add_argument("--queries",type=int,default=2000)
    p.add_argument("--layout-records",type=int,default=512)
    p.add_argument("--record-kib",type=int,default=4)
    p.add_argument("--seed",type=int,default=42)
    p.add_argument("--bin",default=None,help="optional compiled kokob binary for real replay workload")
    p.add_argument("--replay-events",type=int,nargs="+",default=[16,64,256])
    p.add_argument("--rounds",type=int,default=3)
    p.add_argument("--output",default="a7-benchmark.json")
    args=p.parse_args()
    if not(1<=args.entries<=200000 and 1<=args.queries<=100000 and 128<=args.layout_records<=4096 and 1<=args.record_kib<=256 and 1<=args.rounds<=30 and all(1<=n<=4096 for n in args.replay_events)):
        p.error("workload bounds exceeded")
    rng=random.Random(args.seed)
    rows=[(hashlib.sha256(i.to_bytes(8,"little")).digest(),i) for i in range(args.entries)]
    rng.shuffle(rows)
    queries=[rows[rng.randrange(len(rows))] if i%5 else (b"missing"+i.to_bytes(8,"little"),None) for i in range(args.queries)]
    records=[rng.randbytes(args.record_kib*1024) for _ in range(args.layout_records)]
    order=[rng.randrange(len(records)) for _ in range(args.queries)]
    with tempfile.TemporaryDirectory(prefix="kokob-a7-") as tmp:
        root=Path(tmp)
        report={"seed":args.seed,"os":platform.platform(),"python":platform.python_version(),"entries":args.entries,"queries":args.queries,"record_bytes":args.record_kib*1024,
                "limitations":"Python data structure prototypes; no LSM compaction, no transaction protocol, no directory fsync, uncontrolled OS cache; replay includes process startup.",
                "index_prototypes":index_cases(rows,queries),"layout_prototypes":layouts(root,records,order)}
        if args.bin:report["kokob_replay"]=replay_cases(Path(args.bin).resolve(),root,args.replay_events,args.rounds)
    Path(args.output).write_text(json.dumps(report,indent=2)+"\n")
if __name__=="__main__":main()
