#!/usr/bin/env python3
"""Regenerate derived tables and figures from archived HW1 measurements (never writes res/)."""
import csv, re, statistics as st, collections as co
from pathlib import Path
import matplotlib
matplotlib.use('Agg')
import matplotlib.pyplot as plt
ROOT=Path(__file__).resolve().parent.parent.parent
RES=ROOT/'res'; OUT=ROOT/'report'; FIG=OUT/'figures'; DER=OUT/'derived'
FIG.mkdir(exist_ok=True); DER.mkdir(exist_ok=True)
H=6; NS=[1,2,4,6,8,12]; I=15111111
LOCKS=['tas','ttas','ttas_backoff','ticket','pthread_mutex']; LABELS=['TAS','TTAS','Backoff','Ticket','Mutex']; COLORS=['#b44d42','#2976a3','#12806b','#7858a5','#b37c23']
plt.rcParams.update({'font.size':10,'axes.spines.top':False,'axes.spines.right':False,'figure.dpi':150,'axes.titleweight':'bold','axes.labelcolor':'#243447','text.color':'#243447','axes.titlesize':12,'legend.fontsize':9})
def rows(p): return list(csv.DictReader((RES/p).open()))
def save(name,fields,data):
    with (DER/name).open('w',newline='') as f:
        w=csv.DictWriter(f,fieldnames=fields); w.writeheader(); w.writerows(data)
def plot(name,title,xlabel,ylabel,draw,figsize=(7.4,3.8)):
    fig,ax=plt.subplots(figsize=figsize); draw(ax); ax.set(title=title,xlabel=xlabel,ylabel=ylabel); ax.grid(axis='y',alpha=.22); ax.set_axisbelow(True); fig.tight_layout(); fig.savefig(FIG/(name+'.png'),dpi=200,bbox_inches='tight'); plt.close(fig)
def line(ax,x,y,j,label=None): ax.plot(x,y,marker='o',lw=1.8,ms=4,color=COLORS[j],label=label or LABELS[j])
def bars(ax,x,series,labels,colors):
    width=.78/len(series)
    for j,ys in enumerate(series): ax.bar([i+(j-(len(series)-1)/2)*width for i in range(len(x))],ys,width,label=labels[j],color=colors[j])
    ax.set_xticks(range(len(x)),x); ax.legend(frameon=False)
raw=rows('8/amdahl_sweep_runs.csv'); grouped=co.defaultdict(list)
for r in raw: grouped[float(r['F']),r['lock'],int(r['N'])].append(r)
serial={f:st.median(float(p.read_text()) for p in (RES/'8/runs').glob(f'serial_F{f}_r*.txt')) for f in [.5,.1]}
metrics=[]; m={}; perf={}
for (f,l,n),rr in grouped.items():
    good=[float(r['time_s']) for r in rr if r['ok']=='1' and r['time_s'] not in ('time_out','timeout','NA','N/A','')]
    valid=len(good)==3 and len(rr)==3
    t=st.median(good) if valid else None; s=serial[f]/t if t else None; e=(1/s-1/n)/(1-1/n) if s and 2<=n<=H else None
    d=dict(F=f,lock=l,N=n,runs=len(rr),valid_runs=len(good),status='OK' if valid else 'TIMEOUT_OR_INVALID',median_time_s=t,min_time_s=min(good) if good else None,max_time_s=max(good) if good else None,serial_median_s=serial[f],speedup=s,amdahl_target=1/(f+(1-f)/min(n,H)),amdahl_measured=1/(({.5:.503024,.1:.092999}[f])+(1-{.5:.503024,.1:.092999}[f])/min(n,H)),karp_flatt=e)
    metrics.append(d); m[f,l,n]=d
    counts=[]
    for r in rr:
        if r['ok']!='1': continue
        p=RES/f'8/perf/perf_{l}_N{n}_F{f}_r{r["run"]}.log'
        txt=p.read_text(); dct={}
        for ev in ['task-clock','context-switches','cycles','instructions','cache-misses']:
            match=re.search(r'^\s*([\d,.]+)\s+(?:msec\s+)?'+ev+r'\b',txt,re.M)
            if match: dct[ev]=float(match.group(1).replace(',',''))
        if len(dct)==5:
            dct['IPC']=dct['instructions']/dct['cycles']; counts.append(dct)
    if counts:
        perf[f,l,n]={k:st.median([a[k] for a in counts]) for k in counts[0]}; perf[f,l,n]['samples']=len(counts)
save('amdahl_metrics.csv',list(metrics[0]),metrics)
pr=[dict(F=f,lock=l,N=n,**v) for (f,l,n),v in perf.items()]; save('perf_medians.csv',list(pr[0]),pr)
for f in [.5,.1]:
    def draw(ax):
        for j,l in enumerate(LOCKS): line(ax,NS,[m[f,l,n]['speedup'] if m[f,l,n]['speedup'] is not None else float('nan') for n in NS],j)
        ax.plot(NS,[m[f,'tas',n]['amdahl_target'] for n in NS],'k--',marker='s',ms=4,label='Amdahl target (capped at H)')
        ax.plot(NS,[m[f,'tas',n]['amdahl_measured'] for n in NS],':',color='#78838b',label='Amdahl calibrated F')
        ax.axhline(1,color='#8b9298',lw=.8); ax.axvspan(6.05,12.2,color='#e8ecf0',alpha=.5); ax.set_xticks(NS); ax.set_ylim(bottom=0); ax.legend(ncol=2,frameon=False,loc='best'); ax.text(.99,.02,'Ticket: 3/3 timeouts at N=8,12',transform=ax.transAxes,ha='right',fontsize=8)
    plot('speedup_F'+str(f).replace('.','_'),f'Measured speedup | F = {f}','Worker threads N','Speedup (serial / locked)',draw)
    def draw_e(ax):
        for j,l in enumerate(LOCKS): line(ax,[2,4,6],[m[f,l,n]['karp_flatt'] for n in [2,4,6]],j)
        ax.axhline(f,color='black',ls='--',label='Target F'); ax.set_xticks([2,4,6]); ax.legend(ncol=3,frameon=False)
    plot('karp_F'+str(f).replace('.','_'),f'Karp-Flatt effective serial fraction | F = {f}','Worker threads N','e(N)',draw_e)
# Other experiments, parsed from text and CSV exactly as archived.
race=[]
for C,path in [(64,'3/no_lock_results.txt'),(16,'4/change_c_results.txt')]:
    for s in (RES/path).read_text().splitlines():
        z=re.search(r'Target_F=([\d.]+)',s)
        if z: f=float(z.group(1))
        a=s.split()
        if len(a)==6 and a[0].isdigit():
            n,et,at,eh,ah,t=a; race.append(dict(C=C,F=f,N=int(n),expected_total=int(et),actual_total=int(at),expected_hist=int(eh),actual_hist=int(ah),time_s=float(t),total_loss_pct=100*(1-int(at)/int(et)),hist_loss_pct=100*(1-int(ah)/int(eh))))
save('race_metrics.csv',list(race[0]),race)
def draw_race(ax):
    for j,(c,f) in enumerate([(64,.5),(64,.1),(16,.5),(16,.1)]):
        rr=[r for r in race if (r['C'],r['F'])==(c,f)]; line(ax,[r['N'] for r in rr],[r['total_loss_pct'] for r in rr],j,f'C={c}, W={1 if f==.5 else 9}')
    ax.set_xticks([2,4,6]); ax.set_ylim(0,100); ax.legend(frameon=False,ncol=2)
plot('race_loss','No-lock experiment: lost record updates','Worker threads N','Lost total (%)',draw_race)
pet=co.defaultdict(list)
for s in (RES/'5/peterson_runs.txt').read_text().splitlines():
    if s.startswith('=== Version:'): variant=s.split()[2]
    a=s.split()
    if len(a)==7 and a[0].isdigit(): pet[variant].append(a)
plot('peterson','Peterson stress test: ten repetitions each','Variant','Repetitions',lambda ax: bars(ax,list(pet),[[sum(a[5]==v for a in pet[k]) for k in pet] for v in ['OK','RACE_MISMATCH','HANG']],['Correct','Mismatch','Timeout'],['#12806b','#b44d42','#7858a5']))
fair=[]
for s in (RES/'7/fairness_results.txt').read_text().splitlines():
    a=s.split();
    if len(a)>=5 and a[-4] in ('6','12') and a[-1].isdigit(): fair.append(dict(lock=' '.join(a[:-4]),N=int(a[-4]),ratio=float(a[-3]),jain=float(a[-2]),total=int(a[-1])))
fl=list(dict.fromkeys(r['lock'] for r in fair)); fd={(r['lock'],r['N']):r for r in fair}
save('fairness.csv',list(fair[0]),fair)
plot('fairness','Fairness: distribution of acquisitions','Lock','Jain index (1 = equal)',lambda ax: (bars(ax,LABELS,[[fd[l,n]['jain'] for l in fl] for n in [6,12]],['N=6','N=12'],['#2976a3','#b37c23']),ax.set_ylim(0,1.08)))
plot('fairness_throughput','Fairness test: total completed acquisitions','Lock','Acquisitions (log scale)',lambda ax: (bars(ax,LABELS,[[fd[l,n]['total'] for l in fl] for n in [6,12]],['N=6','N=12'],['#2976a3','#b37c23']),ax.set_yscale('log')))
unc=[]
for s in (RES/'7/uncontended_cost.txt').read_text().splitlines():
    a=s.split()
    if len(a)==6 and a[-1]=='OK': unc.append(dict(lock=a[0],serial=float(a[1]),locked=float(a[2]),ns=float(a[4])))
save('uncontended.csv',list(unc[0]),unc)
plot('uncontended','Estimated uncontended lock/unlock overhead','Lock','ns per iteration',lambda ax: (ax.bar(LABELS,[r['ns'] for r in unc],color=COLORS),ax.set_ylim(bottom=0)))
pa=rows('6/lock_zoo_runs.csv'); pause={}
for n in [6,12]:
    for v in ['USE_PAUSE','NO_PAUSE']: pause[n,v]=st.median(float(r['time_s']) for r in pa if r['lock']=='TTAS' and float(r['F'])==.1 and int(r['N'])==n and r['variant']==v and r['ok']=='1')
plot('pause','TTAS spin hint comparison | F = 0.1','Worker threads N','Median time (s)',lambda ax: bars(ax,['6','12'],[[pause[n,v] for n in [6,12]] for v in ['USE_PAUSE','NO_PAUSE']],['With PAUSE','Without PAUSE'],['#2976a3','#b37c23']))
fs=rows('9/false_sharing_results.csv'); fsd={(r['variant'],int(r['N'])):r for r in fs}
plot('false_sharing','False sharing: packed versus padded counters','Worker threads N','Elapsed time (s)',lambda ax: bars(ax,['2','4','6'],[[float(fsd[v,n]['time_s']) for n in [2,4,6]] for v in ['packed','padded']],['Packed','64-byte padded'],['#b44d42','#12806b']))
plot('false_sharing_misses','False sharing: cache misses','Worker threads N','Cache misses',lambda ax: bars(ax,['2','4','6'],[[int(fsd[v,n]['cache_misses']) for n in [2,4,6]] for v in ['packed','padded']],['Packed','64-byte padded'],['#b44d42','#12806b']))
# Original handoff CSV contains an unquoted comma in the CPU pair; repair only in a derived table.
hand=[]
for a in csv.reader((RES/'9/handoff_results.csv').open()):
    if a[0]=='placement': fields=a; continue
    if len(a)==9: a=[a[0],','.join(a[1:3]),*a[3:]]
    hand.append(dict(zip(fields,a)))
save('handoff_normalized.csv',fields,hand)
plot('handoff','Ticket-lock acquisition cost','Placement','ns / acquisition',lambda ax: ax.bar(['Cores 0 and 1','Unpinned'],[float(r['ns_per_handoff']) for r in hand if r['status']=='OK'],color=['#2976a3','#12806b']))
print(f'Generated {len(metrics)} configurations, {len(pr)} perf summaries, {len(list(FIG.glob("*.png")))} figures. Raw data unchanged.')
