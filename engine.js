(function (root) {
  'use strict';
  const lower = v => String(v ?? '').toLowerCase();
  const time = v => Date.parse(v);
  const minute = 60000;
  const has = (e, re) => re.test(lower(e.provider));
  const field = (e, name) => Object.entries(e.data || {}).find(([k]) => lower(k) === lower(name))?.[1] || '';
  const number = v => String(v ?? '').trim() ? Number(v) : NaN;
  const match = (e, provider, ids) => has(e, provider) && ids.includes(Number(e.id));
  const is41 = e => match(e, /(^|-)kernel-power$/, [41]);
  const is6008 = e => match(e, /^eventlog$/, [6008]);
  const isBug = e => match(e, /(^bugcheck$|wer-systemerrorreporting$|save dump$)/, [1001]);
  const isApp = e => match(e, /^application error$/, [1000]) || match(e, /^application hang$/, [1002]);
  const isWer = e => match(e, /^windows error reporting$/, [1001]);
  const isLive = e => isWer(e) && /livekernelevent/i.test(field(e, 'EventName') || e.message || '');
  function bugCode(e) {
    if (is41(e)) { const n=number(field(e,'BugcheckCode')); return Number.isFinite(n) && n>0 ? '0x'+n.toString(16).toUpperCase() : ''; }
    if (isBug(e)) { const m = (field(e,'param1') || e.message || '').match(/0x[0-9a-f]+/i); return m ? m[0] : ''; }
    return '';
  }
  function classify(e) {
    if (isBug(e) || (is41(e) && bugCode(e))) return {category:'Bugcheck / BSOD', strength:'recorded', detail:bugCode(e) ? `Stop code ${bugCode(e)}. Analyze a matching dump for the faulting stack.` : 'Windows recorded a bugcheck. A dump is needed for attribution.'};
    if (is41(e) || is6008(e)) return {category:'Unexpected shutdown',strength:'marker',detail:'Recorded after an unclean shutdown. This does not identify PSU, driver or hardware as the cause.'};
    if (has(e, /whea-logger$/)) return {category:'Hardware / firmware',strength:![17,19].includes(Number(e.id)) && Number(e.level)<=2 && Number(e.level)>0 ? 'strong' : 'context',detail:'WHEA hardware error record. Inspect error source, device, firmware and stability; corrected errors alone do not establish the cause.'};
    if (match(e, /^display$/, [4101])) return {category:'Graphics / GPU',strength:'strong',detail:'Display timeout/recovery (TDR). Investigate GPU driver, GPU stability and related hardware.'};
    if (isLive(e)) { const code=lower(field(e,'P1')).replace(/^0x/,''); return {category:['117','141'].includes(code)?'Graphics / GPU':'Live kernel event',strength:'strong',detail:`LiveKernelEvent ${code || '(code unavailable)'}. Inspect the matching live kernel dump; it is not automatically a BSOD.`}; }
    if (has(e,/^(nvlddmkm|amdkmdag|amdwddmg|igfx|igdkmd64|igdkmdn64)$/) && [1,2,3].includes(Number(e.level))) return {category:'Graphics / GPU',strength:'context',detail:'Graphics driver provider warning/error; corroborate with TDR, dump or repeated incidents.'};
    if (match(e,/^(disk|storahci|stornvme|storport|iastor.*|ntfs|microsoft-windows-ntfs)$/, [7,11,15,51,55,57,98,129,140,153,154,157])) return {category:'Storage / I/O',strength:[7,11,55,129,153,154,157].includes(Number(e.id))?'strong':'context',detail:'Storage/controller/filesystem event. Check device health, connection, firmware and controller driver.'};
    if (has(e, /(?:usb|usbhub|usbxhci|ucx)/) && [1,2,3].includes(Number(e.level))) return {category:'USB / controller',strength:'context',detail:'USB/controller warning or error. Check the identified device and driver; this is not proof of power loss.'};
    if (match(e,/kernel-processor-power$/, [37]) || match(e,/kernel-power$/, [86])) return {category:'Thermal / throttling',strength:'context',detail:'Firmware throttling or thermal event. Inspect the event; CPU/GPU temperatures are not inferred.'};
    if (has(e,/^microsoft-windows-(servicing|cbs|windowsupdateclient)$/) && [1,2,3].includes(Number(e.level))) return {category:'Windows servicing context',strength:'context',detail:'Servicing/update error. Verify system files before claiming corruption.'};
    if (match(e,/resource-exhaustion-detector$/, [2004])) return {category:'Memory pressure',strength:'strong',detail:'Windows reported low virtual memory. Check commit usage, pagefile and named processes.'};
    if (has(e,/memorydiagnostics-results$/) && [1,2].includes(Number(e.level))) return {category:'Memory diagnostic',strength:'context',detail:'Review memory diagnostic result; an error may indicate RAM or memory subsystem instability.'};
    if (isApp(e)) return {category:'Application crash / hang',strength:'recorded',detail:`${field(e,'AppName') || field(e,'param0') || 'Application'}; module: ${field(e,'ModuleName') || (Number(e.id)===1000 ? field(e,'param3') : '') || 'not supplied'}. A named module is not necessarily the root cause.`};
    if (match(e,/^service control manager$/, [7000,7001,7009,7011,7023,7024,7026,7031,7034])) return {category:'Service / driver',strength:'context',detail:'Service or driver start/termination problem. It may be a consequence of reboot or another fault.'};
    if (match(e,/kernel-pnp$/, [219,411])) return {category:'Device / driver',strength:'context',detail:'Device or driver initialization issue. Verify device identity and actual device status.'};
    if (match(e,/windowsupdateclient$/, [19,20,43]) || match(e,/^service control manager$/, [7045])) return {category:'Recent system change',strength:'context',detail:'Update or service installation event. Timing alone does not establish causation.'};
    if (isWer(e)) return {category:'Windows Error Reporting',strength:'context',detail:'Windows Error Reporting record. Inspect EventName, faulting application and report details.'};
    if (has(e,/^volmgr$/) && [46,161].includes(Number(e.id))) return {category:'Dump creation',strength:'context',detail:'Crash dump initialization/creation problem. Missing dump does not exclude a crash.'};
    return null;
  }
  function incidents(events) {
    const ordered=events.filter(e=>Number.isFinite(time(e.time))).slice().sort((a,b)=>time(a.time)-time(b.time));
    const system=[]; const other=[];
    const bound=(target)=>{let lo=0,hi=ordered.length;while(lo<hi){const mid=(lo+hi)>>>1;if(time(ordered[mid].time)<target)lo=mid+1;else hi=mid;}return lo;};
    for(const e of ordered) {
      if(is41(e)||is6008(e)||isBug(e)) {
        let g=system[system.length-1];
        // Pair different marker types around the same boot; a second 41 normally starts a new incident.
        if(!g || time(e.time)-g.first>5*minute || (is41(e)&&g.markers.some(is41))) { g={kind:'System restart / crash',first:time(e.time),markers:[]}; system.push(g); }
        g.markers.push(e);
      } else if(isApp(e)||isLive(e)) { other.push({kind:isLive(e)?'Live kernel event':'Application crash / hang',first:time(e.time),markers:[e]}); }
    }
    return [...system,...other].map(g=>{
      const shutdown=g.markers.find(e=>is6008(e)&&Number.isFinite(time(e.shutdownTime))&&time(e.shutdownTime)<=time(e.time));
      const exact=!!shutdown || g.kind!=='System restart / crash';
      const anchor=shutdown?time(shutdown.shutdownTime):g.first;
      const evidence=ordered.slice(bound(anchor-30*minute),bound(anchor+2*minute+1)).filter(e=>!g.markers.includes(e)&&!(is41(e)||is6008(e)||isBug(e))).map(e=>({event:e,...classify(e),offsetMinutes:Math.round((time(e.time)-anchor)/6000)/10})).filter(x=>x.category);
      // Post-boot markers and unrelated application crashes are context, never causal findings.
      const findings=evidence.sort((a,b)=>({strong:0,recorded:1,context:2,marker:3}[a.strength]??4)-({strong:0,recorded:1,context:2,marker:3}[b.strength]??4)||Math.abs(a.offsetMinutes)-Math.abs(b.offsetMinutes));
      return {...g,anchor,exact,anchorLabel:shutdown?'Reported previous shutdown time':g.kind==='System restart / crash'?'Restart marker time (actual crash time unknown)':'Event report time',bugCode:g.markers.map(bugCode).find(Boolean)||'',findings};
    }).sort((a,b)=>b.anchor-a.anchor);
  }
  function nearestSample(samples, incident) { if(!incident.exact) return null; const candidates=samples.filter(s=>{const d=incident.anchor-time(s.time);return d>=0&&d<=5*minute;}); return candidates.sort((a,b)=>time(b.time)-time(a.time))[0]||null; }
  // Event identity and current inventory are deliberately distinguished.
  function components(e, report={}) {
    const rows=[], add=(name,path,source)=>{if(name||path){const n=String(name||String(path).split(/[\\/]/).pop()); const p=String(path||'');if(!rows.some(x=>x.name.toLowerCase()===n.toLowerCase()&&x.path.toLowerCase()===p.toLowerCase()))rows.push({name:n,path:p,source});}};
    const f=(...keys)=>keys.map(k=>field(e,k)).find(Boolean)||'';
    const base=p=>String(p||'').split(/[\\/]/).pop().toLowerCase();
    const filePath=p=>{p=String(p||'').trim();const m=p.match(/^"([^"]+)"|^(.+?\.(?:sys|exe|dll))(?=\s|$)/i);return m?m[1]||m[2]:'';};
    const normalize=p=>{const w=report.windowsDirectory||'';p=filePath(p);if(w)p=p.replace(/^\\SystemRoot(?=\\)/i,()=>w).replace(/^%SystemRoot%(?=\\)/i,()=>w).replace(/^system32(?=\\)/i,()=>w+'\\System32');return p.replace(/^\\\?\?\\(?=[a-z]:\\)/i,'');};
    const app=isApp(e), wer=isWer(e), scm=has(e,/^service control manager$/), pnp=has(e,/kernel-pnp$/);
    if(app){const crash=Number(e.id)===1000;add(f('AppName','param0'),f('AppPath',...(crash?['param10']:[])),'Event application');if(crash)add(f('ModuleName','param3'),f('ModulePath','param11'),'Event fault module');}
    if(wer&&/^(appcrash|bex64?|apphang.*)$/i.test(f('EventName'))){add(f('P1'),'','WER application name');if(/^(appcrash|bex64?)$/i.test(f('EventName')))add(f('P4'),'','WER module name');}
    const services=[...(report.kernelDrivers||[]),...(report.services||[])];
    const driverNames=[];
    if(match(e,/^display$/,[4101]))driverNames.push(f('param0','DriverName'));
    if(has(e,/^(nvlddmkm|amdkmdag|amdwddmg|igfx|igdkmd64|igdkmdn64|disk|storahci|stornvme|storport|iastor.*|ntfs)$/))driverNames.push(e.provider);
    if(scm)driverNames.push(f('ServiceName','param0'));
    if(pnp){driverNames.push(f('DriverName','ServiceName'));const id=f('DeviceInstanceId','DeviceInstanceID','DeviceId');for(const d of report.devices||[])if(id&&lower(d.PNPDeviceID)===lower(id))driverNames.push(d.Service);}
    for(const name of driverNames.filter(Boolean)){
      const k=lower(name).replace(/^\\driver\\/,'').replace(/\.sys$/,'');const matches=services.filter(s=>[s.Name,s.DisplayName,base(normalize(s.PathName)).replace(/\.sys$/i,'')].some(v=>lower(v)===k));
      if(matches.length)for(const s of matches)add(s.Name,normalize(s.PathName),'Current service/driver inventory; historical path unverified');else add(name,'','Event/provider name; path unavailable');
    }
    for(const r of rows.slice())if(!r.path&&/\.exe$/i.test(r.name))for(const p of report.processes||[])if(p.path&&base(p.path)===lower(r.name))add(r.name,p.path,'Current process name match; historical path unverified');
    return rows;
  }
  const api={classify,incidents,nearestSample,bugCode,components};
  if(typeof module!=='undefined'&&module.exports)module.exports=api;else root.CrashLens=api;
})(typeof globalThis!=='undefined'?globalThis:this);
