# Self-contained HTML reports (Plotly from a CDN), written next to the CSV results.

const PLOTLY = "https://cdn.jsdelivr.net/npm/plotly.js-dist-min@2.35.2/plotly.min.js"
const SERIES_COLORS = ["#257de0", "#f47230", "#00b894", "#f2a600", "#ee7fac", "#008a17", "#6a4ce2", "#ec4647"]

_json(x) = replace(JSON.json(x), "</" => "<\\/")
_clean(v) = v === missing || (v isa AbstractFloat && !isfinite(v)) ? nothing : v
_records(df::DataFrame) = [Dict(String(k) => _clean(v) for (k, v) in pairs(r)) for r in eachrow(df)]

const _CSS = """
:root{--bg:#fff;--fg:#1c1c1c;--fg2:#5f6368;--line:#e3e3e3;--card:#fafafa;--acc:#1b64be}
@media (prefers-color-scheme:dark){:root{--bg:#161616;--fg:#ececec;--fg2:#a0a0a0;--line:#333;--card:#1e1e1e;--acc:#5ea2f0}}
body{font:14px/1.45 system-ui,-apple-system,Segoe UI,sans-serif;background:var(--bg);color:var(--fg);margin:0;padding:24px;max-width:1280px;margin:auto}
h1{font-size:22px;margin:0 0 4px}h2{font-size:17px;margin:28px 0 8px}h3{font-size:15px;margin:18px 0 6px}
.meta{color:var(--fg2);margin-bottom:12px}.note{color:var(--fg2);font-size:12.5px;max-width:900px}
.card{background:var(--card);border:1px solid var(--line);border-radius:10px;padding:14px 16px;margin:12px 0}
.row{display:grid;grid-template-columns:1fr 1fr;gap:12px}@media(max-width:900px){.row{grid-template-columns:1fr}}
.chart{height:340px}.chart.tall{height:400px}
table{border-collapse:collapse;font-variant-numeric:tabular-nums;font-size:13px;width:100%}
th,td{padding:5px 8px;border-bottom:1px solid var(--line);text-align:right;white-space:nowrap}th:first-child,td:first-child,th:nth-child(2),td:nth-child(2){text-align:left}
th{color:var(--fg2);font-weight:600}td.best{font-weight:700}
select{font:inherit;padding:4px 8px;border-radius:6px;border:1px solid var(--line);background:var(--bg);color:var(--fg)}
.wrap{overflow-x:auto}
"""

const _JS_COMMON = raw"""
const css=v=>getComputedStyle(document.documentElement).getPropertyValue(v).trim();
const COLORS=["#257de0","#f47230","#00b894","#f2a600","#ee7fac","#008a17","#6a4ce2","#ec4647"];
const fmt=(v,d=0)=>v==null||isNaN(v)?"–":Number(v).toLocaleString("en-GB",{maximumFractionDigits:d,minimumFractionDigits:d});
function layout(extra){const fg=css('--fg2'),ln=css('--line');return Object.assign({margin:{l:60,r:16,t:10,b:44},paper_bgcolor:'rgba(0,0,0,0)',plot_bgcolor:'rgba(0,0,0,0)',
 font:{color:fg,size:12},xaxis:{gridcolor:ln,zerolinecolor:ln},yaxis:{gridcolor:ln,zerolinecolor:fg,zerolinewidth:1},legend:{orientation:'h',y:-0.18},hovermode:'x unified'},extra||{});}
const cfg={displaylogo:false,responsive:true};
function bands(x,rows,qc,color,name){ // quantile fan: outer to inner pairs, then median
 const pairs=[[0,qc.length-1],[1,qc.length-2],[2,qc.length-3]].filter(([a,b])=>a<b);const op=[0.15,0.25,0.4];const tr=[];
 pairs.forEach(([a,b],k)=>{tr.push({x,y:rows.map(r=>r[qc[a]]),line:{width:0},hoverinfo:'skip',showlegend:false,type:'scatter',mode:'lines'});
  tr.push({x,y:rows.map(r=>r[qc[b]]),fill:'tonexty',fillcolor:hexa(color,op[k]),line:{width:0},name:`${qc[a].slice(1)}–${qc[b].slice(1)}%`,type:'scatter',mode:'lines',hoverinfo:'skip'});});
 const mid=qc[(qc.length-1)/2|0];tr.push({x,y:rows.map(r=>r[mid]),line:{color,width:2},name:name||'median',type:'scatter',mode:'lines'});return tr;}
function hexa(h,a){const n=parseInt(h.slice(1),16);return `rgba(${n>>16&255},${n>>8&255},${n&255},${a})`;}
"""

function _page(title, body, data, js)
    return """<!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>$title</title><style>$_CSS</style><script src="$PLOTLY"></script></head><body>
$body
<script>const DATA=$(_json(data));
$_JS_COMMON
$js
</script></body></html>"""
end

function report_ranges(res, meta, qs)
    qc = _qcols(qs)
    data = Dict("meta" => meta, "qc" => qc, "hourly" => _records(res["hourly"]), "profile" => _records(res["profile"]),
                "stats" => nrow(res["period_stats"]) > 0 ? _records(res["period_stats"]) : [])
    body = """
<h1>NPF error ranges</h1>
<div class="meta">$(meta["period"]) · information until $(meta["issue_utc"]) UTC · error = actual − D2CF forecast net position (MW; &gt; 0: the zone exported more or imported less than forecast)</div>
<div class="card">Model <select id="model"></select> Zone <select id="zone"></select> Days <select id="dt"><option value="all">all days</option><option value="weekday">weekdays</option><option value="weekend">weekends</option></select></div>
<div class="row"><div class="card"><h3>Error range by hour of day (local time)</h3><div id="c-prof" class="chart"></div>
<p class="note">Bands: central 50%, 90% and 98% of hourly errors; line: median. Quantiles are averaged over the days of the period.</p></div>
<div class="card"><h3>Statistics of the whole period</h3><div id="t-stats" class="wrap"></div>
<p class="note">From $(meta["bootstrap"]) simulated versions of the period, built from historical days of the same season in blocks of $(meta["block_days"]) days on average (by default each simulation takes its days from one past year). Bias = mean error; P1/P99 = 1st/99th percentile of the period's hourly errors. "Realised" is filled in when the period is already over.</p></div></div>
<div class="card"><h3>Hourly error range over the period</h3><div id="c-hourly" class="chart tall"></div><p class="note">Dots: realised hourly error, where known.</p></div>
"""
    js = raw"""
const M=[...new Set(DATA.hourly.map(r=>r.model))],Z=[...new Set(DATA.hourly.map(r=>r.zone))];
const sel=(id,v)=>{const s=document.getElementById(id);v.forEach(x=>s.add(new Option(x.replace('_','-'),x)));s.onchange=draw;};
sel('model',M);sel('zone',Z);document.getElementById('dt').onchange=draw;
const SN={bias:'Bias (mean error)',mae:'MAE',rmse:'RMSE',p01:'P1 of hourly errors',p05:'P5',p95:'P95',p99:'P99 of hourly errors',maxabs:'Largest |error|'};
function draw(){const m=model.value,z=zone.value,dt=document.getElementById('dt').value,qc=DATA.qc;
 const pr=DATA.profile.filter(r=>r.model==m&&r.zone==z&&r.daytype==dt);
 Plotly.react('c-prof',bands(pr.map(r=>r.hour),pr,qc,COLORS[0]),layout({xaxis:{title:'hour',dtick:2,gridcolor:css('--line')},yaxis:{title:'MW',gridcolor:css('--line'),zerolinecolor:css('--fg2')}}),cfg);
 const hr=DATA.hourly.filter(r=>r.model==m&&r.zone==z);const x=hr.map(r=>r.time_local);
 const tr=bands(x,hr,qc,COLORS[0]);const known=hr.filter(r=>r.actual_error!=null);
 if(known.length)tr.push({x:known.map(r=>r.time_local),y:known.map(r=>r.actual_error),mode:'markers',marker:{size:3,color:COLORS[1]},name:'realised',type:'scatter'});
 Plotly.react('c-hourly',tr,layout({yaxis:{title:'MW',gridcolor:css('--line'),zerolinecolor:css('--fg2')}}),cfg);
 const st=DATA.stats.filter(r=>r.model==m&&r.zone==z);
 document.getElementById('t-stats').innerHTML=st.length?`<table><tr><th>Statistic</th><th></th><th>5%</th><th>25%</th><th>median</th><th>75%</th><th>95%</th><th>Realised</th></tr>`+
  st.map(r=>`<tr><td>${SN[r.stat]||r.stat}</td><td></td><td>${fmt(r.p05)}</td><td>${fmt(r.p25)}</td><td>${fmt(r.p50)}</td><td>${fmt(r.p75)}</td><td>${fmt(r.p95)}</td><td>${fmt(r.realised)}</td></tr>`).join('')+'</table>'
  :'<p class="note">This model gives hourly ranges only (period statistics come from the climatology model).</p>';}
draw();
"""
    return _page("NPF error ranges", body, data, js)
end

function report_backtest(res, meta)
    data = Dict("meta" => meta, "summary" => _records(res["summary"]), "periods" => _records(res["periods"]))
    models = join(("<li><b>$(m["name"])</b>: <code>$(m["spec"])</code></li>" for m in meta["models"]), "")   # spec: the config settings
    body = """
<h1>NPF error model backtest</h1>
<div class="meta">$(meta["period"]) periods $(meta["from"]) – $(meta["to"]) · issued $(meta["lead_days"]) days before each period · each fit uses only data before its issue time · data until $(meta["data_until_utc"]) UTC</div>
<div class="card"><h3>How to read this</h3><p class="note"><b>Pinball loss</b> (MW): average quantile loss of the hourly ranges; lower is better, and it rewards ranges that are both narrow and right. <b>Skill</b>: 1 − pinball / pinball of the reference model <b>$(meta["reference"])</b>; above 0 is better than the reference. <b>Coverage</b>: share of hours inside the 50/90/98% ranges; a well calibrated model is close to 0.50 / 0.90 / 0.98. <b>Interval score 90</b>: width of the 90% range plus penalties for misses (MW, lower is better). <b>Period … in 90%</b>: share of periods whose realised bias, MAE, P1 or P99 fell inside the model's 90% range (target 0.90; climatology only).</p><ul class="note">$models</ul></div>
<div class="card"><h3>Summary</h3>Zone <select id="zsel"></select><div id="t-sum" class="wrap"></div></div>
<div class="row"><div class="card"><h3>Skill by zone</h3><div id="c-skill" class="chart"></div></div>
<div class="card"><h3>Coverage of the hourly ranges (all zones)</h3><div id="c-cov" class="chart"></div><p class="note">Groups: the 50%, 90% and 98% ranges. Black ticks: their nominal coverage.</p></div></div>
<div class="card"><h3>Pinball loss per period</h3><div id="c-time" class="chart"></div></div>
<div class="card"><h3>Calibration of the period statistics (PIT)</h3>Statistic <select id="pitsel"><option value="bias">bias (mean error)</option><option value="mae" selected>MAE</option><option value="p01">P1</option><option value="p99">P99</option></select><div id="c-pit" class="chart"></div><p class="note">Where each period's realised value fell within the simulated distribution (0 = below all simulations, 1 = above all). A flat histogram means well calibrated; a U shape means the ranges are too narrow, a hump too wide; a slope means a bias.</p></div>
"""
    js = raw"""
const S=DATA.summary,P=DATA.periods,M=[...new Set(S.map(r=>r.model))],Z=[...new Set(S.map(r=>r.zone))].sort((a,b)=>a=='ALL'?-1:b=='ALL'?1:a.localeCompare(b));
const zs=document.getElementById('zsel');['(all rows)',...Z].forEach(z=>zs.add(new Option(z.replace('_','-'),z)));zs.value='ALL';zs.onchange=table;
const cols=[['skill','Skill',2],['pinball','Pinball',0],['cov50','Cov 50%',2],['cov90','Cov 90%',2],['cov98','Cov 98%',2],['is90','Int. score 90',0],['period_bias_in90','Period bias in 90%',2],['period_mae_in90','Period MAE in 90%',2],['period_p01_in90','P1 in 90%',2],['period_p99_in90','P99 in 90%',2],['periods','Periods',0]];
function table(){const z=zs.value,rows=S.filter(r=>z=='(all rows)'||r.zone==z);
 const best={};rows.forEach(r=>{if(r.pinball!=null&&(best[r.zone]==null||r.pinball<best[r.zone]))best[r.zone]=r.pinball;});
 document.getElementById('t-sum').innerHTML='<table><tr><th>Model</th><th>Zone</th>'+cols.map(c=>`<th>${c[1]}</th>`).join('')+'</tr>'+
 rows.map(r=>`<tr><td>${r.model}</td><td>${r.zone.replace('_','-')}</td>`+cols.map(c=>`<td class="${c[0]=='pinball'&&r.pinball==best[r.zone]?'best':''}">${fmt(r[c[0]],c[2])}</td>`).join('')+'</tr>').join('')+'</table>';}
table();
const zz=Z.filter(z=>z!='ALL');
Plotly.newPlot('c-skill',M.map((m,i)=>({type:'bar',name:m,x:zz.map(z=>z.replace('_','-')),y:zz.map(z=>(S.find(r=>r.model==m&&r.zone==z)||{}).skill),marker:{color:COLORS[i%8]}})),layout({barmode:'group',hovermode:'closest',yaxis:{title:'skill',gridcolor:css('--line'),zerolinecolor:css('--fg2'),tickformat:'.1%'}}),cfg);
const lv=[['cov50',.5],['cov90',.9],['cov98',.98]];
const ct=M.map((m,i)=>({type:'bar',name:m,x:lv.map(l=>l[0].replace('cov','')+'%'),y:lv.map(l=>(S.find(r=>r.model==m&&r.zone=='ALL')||{})[l[0]]),marker:{color:COLORS[i%8]}}));
ct.push({type:'scatter',mode:'markers',name:'nominal',x:lv.map(l=>l[0].replace('cov','')+'%'),y:lv.map(l=>l[1]),marker:{symbol:'line-ew',size:40,line:{width:2,color:css('--fg')}}});
Plotly.newPlot('c-cov',ct,layout({barmode:'group',hovermode:'closest',xaxis:{type:'category'},yaxis:{range:[0,1],tickformat:'.0%',gridcolor:css('--line'),title:'share of hours inside'}}),cfg);
const ps=[...new Set(P.map(r=>r.period_start))].sort();
Plotly.newPlot('c-time',M.map((m,i)=>({type:'scatter',mode:'lines+markers',name:m,x:ps,marker:{size:5,color:COLORS[i%8]},line:{width:2,color:COLORS[i%8]},
 y:ps.map(s=>{const r=P.filter(x=>x.model==m&&x.period_start==s&&x.pinball!=null);const n=r.reduce((a,x)=>a+x.n,0);return n?r.reduce((a,x)=>a+x.pinball*x.n,0)/n:null;})})),layout({yaxis:{title:'MW (all zones)',gridcolor:css('--line')}}),cfg);
const pm=M.filter(m=>P.some(r=>r.model==m&&r.pit_bias!=null));
function pitplot(){const s=document.getElementById('pitsel').value;
 const tr=pm.map(m=>({type:'histogram',name:m,x:P.filter(r=>r.model==m&&r['pit_'+s]!=null).map(r=>r['pit_'+s]),
  xbins:{start:0,end:1,size:0.1},histnorm:'probability',marker:{color:COLORS[M.indexOf(m)%8]}}));
 tr.push({type:'scatter',mode:'lines',x:[0,1],y:[0.1,0.1],name:'ideal (flat)',line:{dash:'dot',width:1.5,color:css('--fg')}});
 Plotly.react('c-pit',tr,layout({barmode:'group',hovermode:'closest',xaxis:{title:'PIT',range:[0,1],gridcolor:css('--line')},yaxis:{title:'share of periods',tickformat:'.0%',gridcolor:css('--line')}}),cfg);}
if(pm.length){document.getElementById('pitsel').onchange=pitplot;pitplot();}
else{document.getElementById('c-pit').outerHTML='<p class="note">No model with period statistics in this backtest.</p>';document.getElementById('pitsel').remove();}
"""
    return _page("NPF error backtest", body, data, js)
end
