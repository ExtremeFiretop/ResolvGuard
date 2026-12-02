<!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.0 Transitional//EN" "http://www.w3.org/TR/xhtml1/DTD/xhtml1-transitional.dtd">
<!-- ResolvGuard WebUI Integration v1 -->
<html xmlns="http://www.w3.org/1999/xhtml">
<head>
<meta http-equiv="X-UA-Compatible" content="IE=Edge" />
<meta http-equiv="Content-Type" content="text/html; charset=utf-8" />
<meta http-equiv="Pragma" content="no-cache" />
<title>ResolvGuard - DNS Health</title>
<link rel="shortcut icon" href="images/favicon.png" />
<link rel="stylesheet" type="text/css" href="index_style.css" />
<link rel="stylesheet" type="text/css" href="form_style.css" />
<script type="text/javascript" src="/js/jquery.js"></script>
<script type="text/javascript" src="/js/httpApi.js"></script>
<script type="text/javascript" src="/state.js"></script>
<script type="text/javascript" src="/general.js"></script>
<script type="text/javascript" src="/popup.js"></script>
<script type="text/javascript" src="/help.js"></script>
<script type="text/javascript" src="/client_function.js"></script>
<script type="text/javascript" src="/validator.js"></script>
<style type="text/css">
/* Keep ASUS navigation and page chrome; isolate the embedded dashboard in an about:srcdoc iframe. */
#rg-native-panel { background:#101d24; border:1px solid #294048; border-radius:14px; overflow:hidden; width:100%; min-height:560px; }
#rg-native-panel iframe { display:block; width:100%; height:1350px; border:0; background:#091016; }
#rg-shell-title { color:#eff5f5; padding:14px 18px 0; background:#101d24; font-size:17px; font-weight:bold; }
#rg-shell-subtitle { padding:4px 18px 10px; background:#101d24; color:#9ab3b9; font-size:12px; }
#rg-native-host { padding:8px; background:#26353a; }
/* The ASUS action_wait spinner is a timer, not a completion signal. The
   embedded dashboard uses its own correlated-result progress dialog. */
#Loading { display:none!important; }
#rg-progress-backdrop[hidden] { display:none!important; }
#rg-progress-backdrop { position:fixed; inset:0; z-index:30000; display:flex;
  align-items:center; justify-content:center; background:rgba(4,11,15,.78);
  padding:20px; backdrop-filter:blur(3px); }
#rg-progress-dialog { width:min(410px,100%); padding:25px; background:#14242c;
  color:#edf6f5; border:1px solid #40616a; border-radius:16px;
  box-shadow:0 22px 65px rgba(0,0,0,.6); font:14px/1.5 Inter,Arial,sans-serif; }
#rg-progress-top { display:flex; align-items:center; gap:15px; }
#rg-progress-spin { width:38px; height:38px; flex-shrink:0; border-radius:50%;
  border:4px solid #33565b; border-top-color:#63e8b6; animation:rg-progress-spin .8s linear infinite; }
#rg-progress-spin.rg-done { animation:none; border-color:#63e8b6; }
#rg-progress-spin.rg-error { animation:none; border-color:#ff817e; }
@keyframes rg-progress-spin { to { transform:rotate(360deg); } }
#rg-progress-title { font-weight:750; font-size:17px; line-height:1.3; }
#rg-progress-status { margin-top:8px; font-size:12px; color:#b7d0d0; min-height:32px; }
#rg-progress-track { width:100%; height:9px; margin-top:14px; overflow:hidden;
  background:#283f46; border-radius:8px; }
#rg-progress-fill { width:0; height:100%; border-radius:8px; background:#63e8b6;
  transition:width .35s ease; }
#rg-progress-number { margin-top:8px; text-align:right; font-weight:750; color:#c0f6e0; }
#rg-progress-caption { font-size:11px; color:#94aeb4; margin:2px 0 0; }
#rg-progress-close { display:block; margin:16px 0 0 auto; background:#1c4953;
  color:#f2faf8; border:1px solid #4e7883; padding:8px 18px; border-radius:10px; cursor:pointer; }
#rg-progress-close[hidden] { display:none!important; }
@media(prefers-reduced-motion:reduce) { #rg-progress-spin { animation:none; } #rg-progress-fill {transition:none;} }
</style>
<script type="text/javascript">
function rgRequestManualCheck() {
  var form=document.getElementById("rg_manual_form");
  if (!form || !form.elements.namedItem("action_script")) return false;
  // A no-navigation action: ASUS may redirect to current_page after applying.
  form.elements.namedItem("current_page").value="";
  // Submit only on an explicit click, never during dashboard initialization.
  form.elements.namedItem("next_page").value="";
  form.submit();
  return true;
}
// Dedicated DNSSEC action; intentionally independent of the existing
// manual policy-health check and any scheduled monitoring/failover actions.
function rgRequestDNSSECDiagnostics() {
  var form=document.getElementById('rg_dnssec_form');
  if(!form || !form.elements.namedItem('action_script'))return false;
  form.elements.namedItem('current_page').value='';
  form.elements.namedItem('next_page').value='';
  form.submit();
  return true;
}
// Use the same firmware-native custom settings transport as MerlinAU:
// fixed service action name, separate namespaced data, preserve other add-ons.
var rgSharedCustomSettings = <% get_custom_settings(); %>;
function rgRequestConfiguration(data) {
  var form=document.getElementById('rg_config_form');
  if(!form || typeof data!=='string' || data.length>560 || !/^[A-Za-z0-9_.:/|_-]+$/.test(data)) return false;
  if(!rgSharedCustomSettings || typeof rgSharedCustomSettings!=='object' || Array.isArray(rgSharedCustomSettings)) return false;
  // The shell accepts only this validated, bounded ASCII data. MerlinAU's
  // amng_custom mechanism can transport it directly, without a base64 tool.
  var merged=Object.create(null);
  Object.keys(rgSharedCustomSettings).forEach(function(key){
    if(key!=='ResolvGuard_config_request') merged[key]=rgSharedCustomSettings[key];
  });
  merged.ResolvGuard_config_request=data;
  // No firmware redirect on a configuration save.
  form.elements.namedItem('current_page').value='';
  form.elements.namedItem('next_page').value='';
  form.elements.namedItem('action_script').value='start_ResolvGuardCfg';
  form.elements.namedItem('amng_custom').value=JSON.stringify(merged);
  form.submit();
  // Keep subsequent saves from this open page in sync with the submitted key.
  rgSharedCustomSettings.ResolvGuard_config_request=data;
  return true;
}
// MerlinAU dismisses the ASUS apply overlay after handling its result.
// A failed or timed-out ResolvGuard request must also release this overlay.
function rgFinishConfiguration() {
  try { if (typeof hideLoading === 'function') hideLoading(); } catch(e) {}
  var overlay=document.getElementById('Loading');
  if (overlay) overlay.style.display='none';
}
// Router results, not action_wait, determine when this reaches 100%.
// The intermediate percentage is an estimate; it never claims a completed
// update or configuration change before the matching request is acknowledged.
var rgOperation={active:false,timer:null,closeTimer:null,started:0,timeout:0,percent:0};
function rgProgressPaint(percent,detail) {
  if(!rgOperation.active) return;
  rgOperation.percent=Math.max(rgOperation.percent,Math.min(100,Math.floor(percent)));
  document.getElementById('rg-progress-fill').style.width=rgOperation.percent+'%';
  document.getElementById('rg-progress-number').textContent=rgOperation.percent+'%';
  document.getElementById('rg-progress-track').setAttribute('aria-valuenow',String(rgOperation.percent));
  if(typeof detail==='string') document.getElementById('rg-progress-status').textContent=detail;
}
function rgProgressDismiss() {
  if(rgOperation.timer) clearInterval(rgOperation.timer);
  if(rgOperation.closeTimer) clearTimeout(rgOperation.closeTimer);
  rgOperation.timer=null;rgOperation.closeTimer=null;rgOperation.active=false;
  document.getElementById('rg-progress-backdrop').hidden=true;
}
function rgBeginOperation(label,timeout) {
  if(rgOperation.active) return false;
  if(rgOperation.timer) clearInterval(rgOperation.timer);
  if(rgOperation.closeTimer) clearTimeout(rgOperation.closeTimer);
  rgOperation={active:true,timer:null,closeTimer:null,started:Date.now(),
    timeout:Math.max(1000,Number(timeout)||25000),percent:0};
  document.getElementById('rg-progress-title').textContent=label;
  document.getElementById('rg-progress-spin').className='';
  document.getElementById('rg-progress-close').hidden=true;
  document.getElementById('rg-progress-caption').textContent='Progress estimated while waiting; 100% requires a router response.';
  document.getElementById('rg-progress-backdrop').hidden=false;
  rgProgressPaint(10,'Submitting an authenticated request to the router…');
  rgOperation.timer=setInterval(function(){
    // Stop short of 100%; the router's matched result controls completion.
    var elapsed=Date.now()-rgOperation.started;
    var estimate=10+80*(1-Math.exp(-elapsed/(rgOperation.timeout*.35)));
    rgProgressPaint(Math.min(90,estimate));
  },500);
  return true;
}
function rgProgressStage(detail,percent) { rgProgressPaint(Math.min(95,Number(percent)||rgOperation.percent),detail); }
function rgEndOperation(succeeded,detail,confirmed) {
  if(!rgOperation.active) return;
  if(rgOperation.timer) clearInterval(rgOperation.timer);
  rgOperation.timer=null;
  var spinner=document.getElementById('rg-progress-spin');
  spinner.className=succeeded?'rg-done':'rg-error';
  if(confirmed){
    rgProgressPaint(100,detail||(succeeded?'Router confirmed completion.':'Router reported an error.'));
    document.getElementById('rg-progress-caption').textContent=succeeded?'Completed and confirmed by router.':'Router responded; this operation needs attention.';
  }else{
    rgProgressPaint(rgOperation.percent,detail||'Router confirmation missing. Check SSH before retrying.');
    document.getElementById('rg-progress-caption').textContent='Unable to confirm completion; percentage intentionally stopped below 100%.';
  }
  if(succeeded&&confirmed){
    rgOperation.closeTimer=setTimeout(rgProgressDismiss,1600);
  }else{
    document.getElementById('rg-progress-close').hidden=false;
  }
}
function initial() {
  if (typeof show_menu === 'function') show_menu();
  rgLoadEmbedded();
}
function rgLoadEmbedded() {
  var frame=document.getElementById('rg_dashboard');
  var template=document.getElementById('rg_inline_dashboard');
  if (!frame || !template || frame.getAttribute('data-rg-loaded')==='1') return;
  frame.setAttribute('data-rg-loaded','1');
  /* about:srcdoc inherits the authenticated parent origin, so the manual
     service-action bridge and /ext/ResolvGuard JSON feeds keep working. */
  frame.srcdoc='<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"></head><body>'+template.innerHTML+'</body></html>';
}
function rgAdjustHeight() {
  var frame=document.getElementById('rg_dashboard');
  if(!frame) return;
  try {
    var doc=frame.contentDocument || frame.contentWindow.document;
    if(!doc || !doc.body || !doc.documentElement) return;
    /* Use actual content height, never the iframe viewport height;
       including documentElement.scrollHeight causes a resize feedback loop. */
    var app=doc.querySelector('.app');
    var appHeight=app?Math.ceil(app.getBoundingClientRect().height):0;
    var size=Math.max(doc.body.scrollHeight,appHeight,600)+8;
    if(Math.abs(frame.offsetHeight-size)>8) frame.style.height=size+'px';
  } catch(e) { /* Fixed-height fallback if browser denies frame measurement. */ }
}
function rgDashboardLoaded() {
  rgAdjustHeight();
  try {
    var doc=document.getElementById('rg_dashboard').contentDocument;
    if(typeof ResizeObserver!=='undefined' && doc && doc.body) {
      var observer=new ResizeObserver(rgAdjustHeight);
      observer.observe(doc.body);
    }
  } catch(e) { /* Fallback remains scrollable in frame. */ }
  setTimeout(rgAdjustHeight,500);
  setTimeout(rgAdjustHeight,1500);
}
</script>
</head>
<body class="bg" onload="initial();">
<div id="TopBanner"></div>
<div id="Loading" class="popup_bg"></div>
<div id="rg-progress-backdrop" hidden>
  <div id="rg-progress-dialog" role="dialog" aria-modal="true" aria-labelledby="rg-progress-title" aria-describedby="rg-progress-status">
    <div id="rg-progress-top"><div id="rg-progress-spin" aria-hidden="true"></div><div id="rg-progress-title">Working…</div></div>
    <div id="rg-progress-status" role="status" aria-live="polite">Waiting for router…</div>
    <div id="rg-progress-track" role="progressbar" aria-label="Estimated operation progress" aria-valuemin="0" aria-valuemax="100"><div id="rg-progress-fill"></div></div>
    <div id="rg-progress-number">0%</div><p id="rg-progress-caption"></p>
    <button type="button" id="rg-progress-close" onclick="rgProgressDismiss()" hidden>Dismiss</button>
  </div>
</div>
<table class="content" cellpadding="0" cellspacing="0" style="margin:0 auto;">
<tr><td width="17">&nbsp;</td><td width="202" valign="top">
<div id="mainMenu"></div><div id="subMenu"></div>
</td><td valign="top">
<div id="tabMenu" class="submenuBlock"></div>
<table width="98%" border="0" cellpadding="0" cellspacing="0">
<tr><td valign="top">
<table width="760px" cellpadding="4" cellspacing="0" class="FormTitle">
<tbody><tr><td valign="top" id="rg-native-host">
<div id="rg-native-panel">
  <div id="rg-shell-title">ResolvGuard — DNS Health Dashboard</div>
  <div id="rg-shell-subtitle">DNS reliability monitoring and independent health checks</div>
  <iframe id="rg_dashboard" title="ResolvGuard dashboard" scrolling="auto" onload="rgDashboardLoaded()"></iframe>
</div>
</td></tr></tbody></table>
</td></tr></table>
</td><td width="10"></td></tr></table>
<!-- The embedded dashboard cannot execute shell code or send arbitrary commands.
     Use the exact hidden_frame identity expected by ASUS start_apply.htm
     and MerlinAU; an arbitrary iframe name can trigger firmware redirects. -->
<iframe name="hidden_frame" id="hidden_frame" title="ResolvGuard command response" style="display:none;width:0;height:0;border:0" aria-hidden="true"></iframe>
<form id="rg_manual_form" method="post" action="start_apply.htm" target="hidden_frame" style="display:none">
  <input type="hidden" name="action_script" value="start_ResolvGuardManualCheck" />
  <input type="hidden" name="action_mode" value="apply" />
  <input type="hidden" name="action_wait" value="0" />
  <input type="hidden" name="current_page" value="" />
  <input type="hidden" name="next_page" value="" />
  <input type="hidden" name="modified" value="0" />
</form>
<form id="rg_dnssec_form" method="post" action="start_apply.htm" target="hidden_frame" style="display:none">
  <input type="hidden" name="action_script" value="start_ResolvGuardDNSSEC" />
  <input type="hidden" name="action_mode" value="apply" />
  <input type="hidden" name="action_wait" value="0" />
  <input type="hidden" name="current_page" value="" />
  <input type="hidden" name="next_page" value="" />
  <input type="hidden" name="modified" value="0" />
</form>
<form id="rg_config_form" name="form" method="post" action="start_apply.htm" target="hidden_frame" style="display:none">
  <input type="hidden" name="action_script" value="" />
  <input type="hidden" name="amng_custom" value="" />
  <input type="hidden" name="action_mode" value="apply" />
  <input type="hidden" name="action_wait" value="0" />
  <input type="hidden" name="current_page" value="" />
  <input type="hidden" name="next_page" value="" />
  <input type="hidden" name="modified" value="0" />
</form>
<div id="footer"></div>

<template id="rg_inline_dashboard">
<style>
:root{--bg:#091016;--panel:#111d24;--panel2:#16262d;--line:#294048;--sub:#91a8b1;--text:#edf6f5;--green:#63e8b6;--green2:#1c9c76;--amber:#ffbd69;--red:#ff817e;--blue:#93c8f9;--muted:#506a72;--shadow:0 14px 60px #02090d70;font-family:Inter,ui-sans-serif,-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif}
*{box-sizing:border-box}html{scroll-behavior:smooth}body{background:var(--bg);color:var(--text);margin:0;min-height:100vh;font-size:14px;line-height:1.45}button,select{font:inherit}button{cursor:pointer}button:focus-visible,select:focus-visible{outline:2px solid var(--green);outline-offset:3px}svg{display:block}.app{min-height:100vh;display:flex}.sidebar{width:245px;flex-shrink:0;border-right:1px solid #21353e;background:#0b151b;display:flex;flex-direction:column;position:sticky;top:0;height:100vh;padding:24px 15px 16px}.logo{display:flex;align-items:center;gap:12px;padding:2px 10px 30px}.logo-mark{display:grid;place-items:center;width:43px;height:43px;border-radius:14px;background:linear-gradient(155deg,#3cd9a1,#09614e);box-shadow:0 3px 26px #1fa77b38}.logo-mark svg{width:28px;height:28px}.brand{font-size:19px;font-weight:800;letter-spacing:-.75px;line-height:1.05}.brand-sub{font-size:10px;letter-spacing:1.6px;text-transform:uppercase;color:#799a9b;margin-top:5px;font-weight:700}.side-section{font-size:10px;color:#607f88;letter-spacing:1.7px;font-weight:800;text-transform:uppercase;padding:0 15px;margin:7px 0 10px}.nav{width:100%;border:0;background:transparent;color:#94aeb5;text-align:left;padding:12px 15px;display:flex;align-items:center;gap:12px;border-radius:11px;margin:2px 0;transition:.18s}.nav svg{height:18px;width:18px}.nav:hover{background:#17282f;color:var(--text)}.nav.active{background:#1a3937;color:#abffda;font-weight:750;box-shadow:inset 3px 0 var(--green)}.side-bottom{margin-top:auto;border-top:1px solid var(--line);padding:17px 10px 0}.small-pill{border:1px solid #34634e;border-radius:100px;color:#a9f0d1;padding:5px 10px;background:#133026;display:inline-flex;align-items:center;gap:7px;font-size:11px;font-weight:700}.dot{display:inline-block;width:7px;height:7px;background:var(--green);border-radius:50%;box-shadow:0 0 0 3px #63e8b61d}.small-note{font-size:11px;color:#6b8991;line-height:1.65;margin-top:12px}.main{width:calc(100% - 245px);max-width:1640px;margin:0 auto;padding:25px 39px 55px}.top{display:flex;align-items:flex-start;justify-content:space-between;gap:18px;margin-bottom:25px}.eyebrow{letter-spacing:1.7px;text-transform:uppercase;color:#83aaac;font-size:11px;font-weight:800}.page-title{font-size:30px;letter-spacing:-1.2px;font-weight:800;margin:4px 0 3px}.desc{color:var(--sub);font-size:13px}.top-tools{display:flex;gap:9px;align-items:center;flex-wrap:wrap;justify-content:flex-end}.tag{padding:7px 11px;border:1px solid #2b4a52;border-radius:9px;color:#92b3b9;font-size:11px;font-weight:750;background:#11232b;white-space:nowrap}.tag.demo{color:#ffe2a4;background:#2b251c;border-color:#61502c}.btn{border-radius:10px;background:#1b3038;color:#e8f7f4;border:1px solid #38535c;padding:10px 14px;display:inline-flex;gap:8px;align-items:center;justify-content:center;font-weight:750;transition:.17s;white-space:nowrap}.btn:hover{filter:brightness(1.17);transform:translateY(-1px)}.btn svg{width:16px;height:16px}.btn.primary{background:var(--green);border-color:var(--green);color:#073026}.btn:disabled{opacity:.48;cursor:not-allowed;transform:none}.hero{background:radial-gradient(ellipse at 84% 14%,var(--rg-hero-halo,#1d77544d),transparent 48%),linear-gradient(115deg,#142b2b,#12212a 72%);border:1px solid #29564b;border-radius:20px;min-height:252px;padding:30px 32px;display:grid;grid-template-columns:1.25fr .8fr;gap:24px;align-items:center;overflow:hidden;position:relative}.hero:after{content:"";position:absolute;border:1px solid var(--rg-hero-ring,#5cd9a41b);border-radius:50%;width:420px;height:420px;right:-90px;top:-140px;pointer-events:none}.hero-kicker{font-size:11px;letter-spacing:1.7px;color:#9adbc5;font-weight:800;text-transform:uppercase;display:flex;align-items:center;gap:9px}.hero h2{font-size:37px;line-height:1.13;letter-spacing:-1.4px;margin:18px 0 9px;max-width:600px}.hero p{color:#b1c7c7;font-size:13px;max-width:510px;margin:0}.hero-meta{display:flex;flex-wrap:wrap;gap:8px;margin-top:22px}.hero-meta span{font-size:11px;border:1px solid #395952;border-radius:100px;padding:7px 11px;color:#b4e1d0;background:#14332d}.heartbeat{position:relative;z-index:1;display:flex;flex-direction:column;align-items:center;justify-content:center;gap:7px;padding:8px 4px}.heart-ring{width:129px;height:129px;border:1px solid #3b97785c;border-radius:50%;display:grid;place-items:center;background:#0d2b27a6;box-shadow:0 0 0 13px #43b18c0d,0 0 0 29px #43b18c06;position:relative}.heart-ring:after{content:"";position:absolute;inset:16px;border:1px dashed #9bf6c42c;border-radius:50%}.heart-ring svg{width:57px;height:57px;color:var(--green);position:relative;z-index:1}.heart-ring.pulse{animation:ring-pulse 1.5s ease-out}.heart-ring.pulse svg{animation:icon-pulse 1.5s ease-out}@keyframes ring-pulse{0%{box-shadow:0 0 0 4px #43b18c33,0 0 0 8px #43b18c22}60%{box-shadow:0 0 0 22px #43b18c0f,0 0 0 44px #43b18c00}100%{box-shadow:0 0 0 13px #43b18c0d,0 0 0 29px #43b18c06}}@keyframes icon-pulse{0%,100%{transform:scale(1)}22%{transform:scale(1.17)}45%{transform:scale(.95)}}.heartbeat.running .heart-ring svg{animation:icon-pulse .85s infinite}.heartbeat.running .heart-ring{border-color:#cfad55}.heart-detail{color:#e4f6ef;font-weight:800;margin-top:13px}.heartbeat small{color:#8db2ae;font-size:11px}.ecg{width:185px;height:35px;margin-top:1px}.ecg path{fill:none;stroke:var(--green);stroke-linejoin:round;stroke-linecap:round;stroke-width:2}.section-head{display:flex;align-items:center;justify-content:space-between;gap:14px;margin:25px 0 14px}.section-head h3{font-size:15px;letter-spacing:-.3px;margin:0;font-weight:800}.hint{color:#7e9ba3;font-size:11px}.stats{display:grid;grid-template-columns:repeat(4,minmax(0,1fr));gap:12px}.stat{background:var(--panel);border:1px solid #2b4149;border-radius:15px;padding:17px 18px;min-height:112px}.stat-label{font-size:11px;color:#92b1b7;display:flex;align-items:center;gap:8px}.stat-label svg{width:15px;height:15px}.stat-val{font-size:27px;font-weight:800;letter-spacing:-1px;margin-top:10px}.stat-sub{font-size:11px;color:#819da5;margin-top:3px}.green{color:var(--green)!important}.amber{color:var(--amber)!important}.red{color:var(--red)!important}.blue{color:var(--blue)!important}.two-col{display:grid;grid-template-columns:minmax(0,1.45fr) minmax(295px,.95fr);gap:16px}.card{background:var(--panel);border:1px solid #2b424a;border-radius:16px;box-shadow:0 10px 26px #00000013;overflow:hidden}.card-pad{padding:20px}.card-head{display:flex;align-items:center;justify-content:space-between;padding:20px 21px 13px;gap:12px}.card-title{font-weight:800;font-size:14px;letter-spacing:-.2px}.card-sub{font-size:11px;color:#84a0a7;margin-top:3px}.text-link{border:0;background:none;color:#85eabf;font-size:11px;font-weight:750;padding:6px;white-space:nowrap}.text-link:hover{text-decoration:underline}.resolve-row{display:flex;align-items:center;gap:12px;justify-content:space-between;padding:15px 21px;border-top:1px solid #223841;background:transparent;width:100%;color:inherit;text-align:left}.resolve-row:hover{background:#182b33}.res-left{display:flex;gap:12px;align-items:center;min-width:0}.status-glyph{height:35px;width:35px;background:#143b32;border-radius:11px;display:grid;place-items:center;color:var(--green);flex-shrink:0}.status-glyph.bad{background:#493026;color:var(--red)}.res-name{font-weight:750;font-size:13px}.res-ip{color:#80a0a7;font-size:11px;font-family:ui-monospace,Consolas,monospace;margin-top:3px}.res-right{display:flex;align-items:center;gap:12px;flex-shrink:0}.res-state{font-size:11px;font-weight:750}.res-right svg{width:15px;height:15px;color:#78949b}.feed{padding:5px 20px 20px;min-height:260px}.event{display:flex;align-items:start;gap:12px;padding:13px 0;border-bottom:1px solid #263942}.event:last-child{border-bottom:0}.event-icon{height:28px;width:28px;border-radius:9px;background:#15392f;color:var(--green);display:grid;place-items:center;flex-shrink:0}.event-icon.warn{background:#423023;color:var(--amber)}.event-icon.info{background:#1b3245;color:var(--blue)}.event-icon svg{width:15px;height:15px}.event-main{min-width:0;flex:1}.event-title{font-size:12px;font-weight:750}.event-body{font-size:11px;color:#849da5;margin-top:3px}.event-time{font-size:10px;color:#73929b;white-space:nowrap}.compact-heat{display:flex;gap:2px;align-items:center;min-width:0}.compact-heat .hcell{height:15px;flex:1;border-radius:2px;min-width:2px;border:0;padding:0}.hcell.ok{background:#3e9b78}.hcell.fail{background:#e99969}.hcell.unknown{background:#395058}.hcell:hover{outline:1px solid #e1f7ec;outline-offset:1px}.history-rows{padding:0 20px 19px}.history-row{margin:14px 0}.history-name{display:flex;justify-content:space-between;gap:10px;font-size:11px;color:#b5d1d2;margin-bottom:7px}.history-name strong{font-weight:700}.legend{display:flex;gap:14px;flex-wrap:wrap;font-size:10px;color:#9ab0b4}.legend span{display:flex;align-items:center;gap:5px}.square{height:8px;width:8px;border-radius:2px;display:inline-block}.timeline{display:flex;justify-content:space-between;color:#688991;font-size:10px;margin:8px 20px 15px}.toolbar{display:flex;flex-wrap:wrap;align-items:center;gap:9px}.toolbar label{color:#7c9fa7;font-size:11px}.select{appearance:none;background:#172b32;border:1px solid #3b535d;border-radius:9px;color:#e4f2f1;padding:10px 31px 10px 12px;min-width:115px;background-image:url('data:image/svg+xml,%3Csvg xmlns="http://www.w3.org/2000/svg" width="12" height="12" viewBox="0 0 24 24" fill="none" stroke="%2390b9b8" stroke-width="3"%3E%3Cpath d="m6 9 6 6 6-6"/%3E%3C/svg%3E');background-position:right 10px center;background-repeat:no-repeat}.tab{display:none}.tab.active{display:block}.metrics-strip{display:grid;grid-template-columns:repeat(3,minmax(0,1fr));gap:12px}.mini-value{font-size:23px;font-weight:800;margin-top:6px}.path-flow{padding:15px 20px 22px;display:grid;grid-template-columns:1fr auto 1fr auto 1fr auto 1fr;align-items:center;gap:7px}.path-node{padding:16px 7px;text-align:center;background:#192d34;border:1px solid #355158;border-radius:12px;min-height:106px;display:flex;flex-direction:column;align-items:center;justify-content:center;gap:7px}.path-node svg{width:24px;height:24px;color:var(--green)}.path-node strong{font-size:12px}.path-node small{font-size:10px;color:#91afb4}.flow-arrow{font-size:20px;color:#739b9c}.note{background:#142b31;border:1px solid #30535d;border-radius:12px;padding:14px 16px;color:#abc6c8;font-size:12px;line-height:1.65}.note.amber-note{background:#2a261e;border-color:#61503c;color:#e7c79f}.exception{display:grid;grid-template-columns:minmax(0,1fr) minmax(0,1fr) auto;gap:15px;align-items:center;padding:16px 20px;border-top:1px solid #2a3e46}.exception .muted{color:#809ba3;font-size:11px;margin-bottom:5px}.exception strong{font-size:13px}.exception code{font-size:11px;overflow-wrap:anywhere}.warn-pill{background:#3c2e24;border:1px solid #795640;color:#fac18f;border-radius:100px;padding:5px 9px;font-size:10px;font-weight:800;white-space:nowrap}.empty{padding:29px 20px;text-align:center;color:#84a8aa}.empty svg{width:28px;height:28px;margin:0 auto 8px}.empty strong{display:block;color:#d9eae8;margin-bottom:5px}.inspector-backdrop{position:fixed;inset:0;background:#0008;z-index:29;display:none}.inspector-backdrop.open{display:block}.inspector{position:fixed;right:0;top:0;bottom:0;z-index:30;width:min(420px,100%);background:#102028;border-left:1px solid #426168;box-shadow:-20px 0 70px #0008;transform:translateX(105%);transition:transform .24s;padding:30px;overflow:auto}.inspector.open{transform:translateX(0)}.inspector-close{float:right;border:1px solid #41606a;background:#19323c;color:#ddeced;border-radius:9px;width:33px;height:33px}.inspector h2{font-size:25px;letter-spacing:-.6px;margin:22px 0 5px}.inspect-field{padding:14px 0;border-bottom:1px solid #2c444b;display:flex;justify-content:space-between;gap:15px;font-size:12px}.inspect-field span{color:#88a9b0}.policy-row{display:flex;justify-content:space-between;gap:12px;padding:12px 0;border-bottom:1px solid #274049;font-size:12px}.policy-row strong{font-size:11px}.footer{color:#65848b;font-size:11px;margin-top:30px;display:flex;justify-content:space-between;gap:16px;flex-wrap:wrap}.spacer{flex:1}.hidden{display:none!important}.alert-caption{background:#392b22;color:#ffe0b1;padding:9px 12px;border-radius:9px;font-size:11px}.tabs-mobile{display:none}.ext{color:var(--green);text-decoration:none}.ext:hover{text-decoration:underline}
@media(max-width:1150px){.main{padding:25px 23px 45px}.sidebar{width:210px}.main{width:calc(100% - 210px)}.stats{grid-template-columns:repeat(2,minmax(0,1fr))}.hero h2{font-size:31px}.two-col{grid-template-columns:1fr}.hero{grid-template-columns:1.25fr .75fr}}
@media(max-width:760px){.app{display:block}.sidebar{width:auto;height:auto;position:relative;padding:15px 18px;border-right:0;border-bottom:1px solid #253f46}.logo{padding:0;margin:0}.sidebar .side-section,.sidebar .nav,.sidebar .side-bottom{display:none}.main{width:100%;padding:20px 15px 45px}.top{display:block;margin-bottom:16px}.page-title{font-size:26px}.top-tools{justify-content:flex-start;margin-top:15px}.hero{padding:22px;grid-template-columns:1fr;gap:9px;min-height:0}.hero h2{font-size:28px}.heartbeat{flex-direction:row;justify-content:flex-start;gap:15px;padding:12px 4px 0}.heart-ring{width:69px;height:69px;box-shadow:0 0 0 7px #43b18c0d}.heart-ring:after{inset:7px}.heart-ring svg{width:34px;height:34px}.heart-detail{margin:0}.heartbeat small{display:block}.ecg{width:95px}.stats{gap:8px}.stat{min-height:104px;padding:13px}.stat-val{font-size:24px}.path-flow{grid-template-columns:1fr;gap:5px}.flow-arrow{transform:rotate(90deg);text-align:center}.exception{grid-template-columns:1fr;gap:7px}.tabs-mobile{display:flex;gap:6px;overflow:auto;padding:0 0 14px}.m-tab{border:1px solid #344f56;background:#14242b;border-radius:9px;padding:9px 13px;color:#9bb6b9;white-space:nowrap}.m-tab.active{background:#1b4740;color:var(--green);border-color:#3d886b}.metrics-strip{grid-template-columns:1fr}.inspector{padding:24px}.event{gap:8px}}
@media(prefers-reduced-motion:reduce){*,*:before,*:after{animation-duration:.01ms!important;transition-duration:.01ms!important;scroll-behavior:auto!important}}
.path-node-verified{border-color:#326d5b;background:#17302e}.path-node-unverified{border-color:#6b5540}.path-node-backup{border-color:#94515a;background:#31272d}.path-node-filtered{border-color:#906d48;background:#302a26}.path-verification{display:grid;grid-template-columns:repeat(3,minmax(0,1fr));gap:9px;padding:0 20px 20px}.path-check{background:#152832;border:1px solid #2d454e;border-radius:10px;padding:12px;display:flex;flex-direction:column;gap:4px}.path-check-label{font-size:11px;color:#a9c5c7;font-weight:750}.path-check strong{font-size:13px}.path-check small{font-size:10px;color:#819fa7}@media(max-width:760px){.path-verification{grid-template-columns:1fr}}

/* DNS exceptions are a stacked card, not three adjacent columns. */
.path-exceptions { display:block; }
.path-exceptions .exception strong, .path-exceptions .exception .muted { overflow-wrap:anywhere; }
.path-exceptions .exception code { display:block; margin-bottom:4px; }
.path-exceptions .warn-pill { justify-self:start; }

/* Keep every visible DNS hop in one row; Unbound adds a fifth node. */
.path-flow { display:flex; }
.path-flow .path-node { flex:1; min-width:0; }
.path-flow .flow-arrow { flex:0 0 auto; }
@media(max-width:760px) { .path-flow { flex-direction:column; } .path-flow .path-node { width:100%; } }

/* Preserve the linear layout unless the current snapshot has scoped upstreams. */
.path-lanes, .path-default-lane { display:contents; }
.path-flow.path-branched { flex-direction:column; align-items:stretch; gap:5px; }
.path-branched .path-node { width:100%; flex:none; overflow-wrap:anywhere; }
.path-branched .flow-arrow { transform:rotate(90deg); text-align:center; }
.path-branched .path-lanes { display:grid; grid-template-columns:repeat(2,minmax(0,1fr)); gap:12px; align-items:start; }
.path-branched .path-default-lane, .path-scoped-lane { display:flex; flex-direction:column; gap:5px; min-width:0; }
.path-branched #pathDnsmasqArrow { display:none; }
.path-lane-label { color:var(--green); text-align:center; font-size:12px; font-weight:750; margin:3px 0 5px; }
.path-scoped-lane .path-lane-label, .path-scoped-lane .flow-arrow, .path-scoped-lane svg { color:var(--blue); }
.path-scoped-lane .path-node { border-color:#365667; }
.path-fork { position:relative; height:25px; width:100%; }
.path-fork:before { content:""; position:absolute; left:50%; top:0; height:12px; border-left:1px solid var(--sub); }
.path-fork:after { content:""; position:absolute; top:12px; bottom:0; left:calc(25% - 3px); right:calc(25% - 3px); border:1px solid var(--sub); border-bottom:0; border-radius:5px 5px 0 0; }
.path-scoped-endpoints { display:grid; gap:3px; width:100%; overflow-wrap:anywhere; }
.path-scoped-endpoints code { font-size:11px; }
@media(max-width:420px) { .path-branched { padding-left:12px; padding-right:12px; } .path-branched .path-lanes { gap:8px; } .path-branched .path-node { padding:12px 5px; } }


/* Consistent event severity in both Recent Activity and full History.
   Keep the text legible: a narrow accent and a quiet tinted row, not solid fill. */
.event {
  --rg-event-accent: var(--blue);
  --rg-event-fill: #93c8f90a;
  --rg-event-border: #93c8f92d;
  --rg-event-icon-bg: #1b3245;
  margin: 6px 0;
  padding: 12px 11px;
  border: 1px solid var(--rg-event-border);
  border-left: 3px solid var(--rg-event-accent);
  border-radius: 10px;
  background: var(--rg-event-fill);
}
.event:last-child { border-bottom: 1px solid var(--rg-event-border); }
.event.event-recovery {
  --rg-event-accent: var(--green);
  --rg-event-fill: #63e8b60b;
  --rg-event-border: #63e8b631;
  --rg-event-icon-bg: #15392f;
}
.event.event-warning {
  --rg-event-accent: var(--amber);
  --rg-event-fill: #ffbd690b;
  --rg-event-border: #ffbd6933;
  --rg-event-icon-bg: #423023;
}
.event.event-critical {
  --rg-event-accent: var(--red);
  --rg-event-fill: #ff817e0c;
  --rg-event-border: #ff817e36;
  --rg-event-icon-bg: #45292b;
}
.event .event-icon {
  color: var(--rg-event-accent);
  background: var(--rg-event-icon-bg);
  font-weight: 800;
}
.event .event-title { line-height: 1.5; overflow-wrap: anywhere; }
.event .event-time { color: #9ab2bb; }
.event-legend { display: flex; flex-wrap: wrap; gap: 8px 14px; }
.event-legend span { display: inline-flex; align-items: center; gap: 6px; font-size: 10px; color: #a7bdc4; }
.event-legend i { width: 7px; height: 7px; border-radius: 50%; background: var(--rg-legend); }
@media(max-width:540px) {
  .event { gap: 9px; }
  .event-time { white-space: normal; text-align: right; }
}

/* Embedded dashboard runs inside the native Merlin ASP shell. */
body.rg-embedded { min-height:0; margin:0; }
body.rg-embedded .app { min-height:0; display:block; }
body.rg-embedded .sidebar { display:none!important; }
body.rg-embedded .main { width:100%; max-width:none; padding:16px 14px 34px; }
body.rg-embedded .tabs-mobile { display:flex; gap:6px; overflow:auto; padding:0 0 14px; }
body.rg-embedded .hero { grid-template-columns:1fr; padding:22px; }
body.rg-embedded .hero h2 { font-size:28px; }
body.rg-embedded .heartbeat { flex-direction:row; justify-content:flex-start; padding:10px 0 0; }
body.rg-embedded .heart-ring { width:72px; height:72px; }
body.rg-embedded .heart-ring svg { width:36px; height:36px; }
body.rg-embedded .heart-detail { margin:0; }
body.rg-embedded .heartbeat { width:100%; min-width:0; gap:15px; }
body.rg-embedded .heart-ring { flex-shrink:0; }
body.rg-embedded .heart-copy { flex:0 1 auto; min-width:0; }
body.rg-embedded .ecg { flex:1 1 0; width:auto; min-width:0; height:35px; }
/* Keep the trace responsive on standalone mobile views as well. */
@media(max-width:760px){
  .heartbeat { width:100%; min-width:0; }
  .heart-ring { flex-shrink:0; }
  .heart-copy { flex:0 1 auto; min-width:0; }
  .ecg { flex:1 1 0; width:auto; min-width:0; }
}
/* On extremely narrow screens, move the ECG below the status text rather
   than truncate the heart icon or obscure the completion label. */
@media(max-width:540px){
  .heartbeat { flex-wrap:wrap; }
  .ecg, body.rg-embedded .ecg { flex:1 1 100%; }
}
@media(max-width:860px){body.rg-embedded .stats{grid-template-columns:repeat(2,minmax(0,1fr))}}

/* Current verified DNS availability drives the Overview, heart and ECG:
   green=preferred healthy, amber=working reduced/backup pool,
   red=no confirmed working active pool or safety hold, grey=no recent data.
   This is presentation only; switching and recovery policy are unchanged. */
.heartbeat {
  --rg-signal: var(--green);
  --rg-signal-glow: #63e8b678;
  --rg-ring: #63e8b637;
  --rg-ring-soft: #63e8b612;
}
.heartbeat.signal-degraded {
  --rg-signal: var(--amber);
  --rg-signal-glow: #ffbd6980;
  --rg-ring: #ffbd6948;
  --rg-ring-soft: #ffbd691b;
}
.heartbeat.signal-critical {
  --rg-signal: var(--red);
  --rg-signal-glow: #ff817e80;
  --rg-ring: #ff817e48;
  --rg-ring-soft: #ff817e1b;
}
.heartbeat.signal-unknown {
  --rg-signal: var(--muted);
  --rg-signal-glow: #79969b32;
  --rg-ring: #79969b32;
  --rg-ring-soft: #79969b0d;
}
.heartbeat .heart-ring {
  border-color: var(--rg-ring);
  box-shadow: 0 0 0 4px var(--rg-ring-soft), 0 0 0 9px var(--rg-ring-soft);
  transition: border-color .25s ease, box-shadow .25s ease;
}
.heartbeat .heart-ring svg { color:var(--rg-signal); }
.heartbeat .heart-ring::after { border-color:var(--rg-ring); }
.heartbeat .heart-ring::before {
  content:"";
  position:absolute;
  inset:6px;
  border:2px solid transparent;
  border-top-color:var(--rg-signal);
  border-right-color:var(--rg-ring);
  border-radius:50%;
  opacity:.74;
  pointer-events:none;
  filter:drop-shadow(0 0 2px var(--rg-signal-glow));
}
/* Both pulses use the active status colour. The return echo gives the
   heart a slightly stronger, compact pulse without triggering another check. */
.heartbeat .heart-ring.pulse {
  animation:rg-ring-pulse 1.5s ease-out, rg-ring-return .95s ease-out 2.95s;
}
.heartbeat .heart-ring.pulse svg {
  animation:icon-pulse 1.5s ease-out, rg-icon-return .95s ease-out 2.95s;
}
@keyframes rg-ring-pulse {
  0% { box-shadow:0 0 0 3px var(--rg-ring),0 0 0 7px var(--rg-ring-soft),0 0 4px 0 var(--rg-signal-glow); }
  45% { box-shadow:0 0 0 8px var(--rg-ring),0 0 0 17px var(--rg-ring-soft),0 0 11px 2px var(--rg-signal-glow); }
  72% { box-shadow:0 0 0 12px var(--rg-ring-soft),0 0 0 19px transparent,0 0 7px 0 var(--rg-signal-glow); }
  100% { box-shadow:0 0 0 4px var(--rg-ring-soft),0 0 0 9px var(--rg-ring-soft),0 0 0 0 transparent; }
}
@keyframes rg-ring-return {
  0% { box-shadow:0 0 0 3px var(--rg-ring),0 0 0 7px var(--rg-ring-soft),0 0 4px 0 var(--rg-signal-glow); }
  42% { box-shadow:0 0 0 10px var(--rg-ring),0 0 0 20px var(--rg-ring-soft),0 0 13px 3px var(--rg-signal-glow); }
  72% { box-shadow:0 0 0 13px var(--rg-ring-soft),0 0 0 20px transparent,0 0 8px 0 var(--rg-signal-glow); }
  100% { box-shadow:0 0 0 4px var(--rg-ring-soft),0 0 0 9px var(--rg-ring-soft),0 0 0 0 transparent; }
}
@keyframes rg-icon-return {
  0%,100% { transform:scale(1); }
  22% { transform:scale(1.21); }
  48% { transform:scale(.96); }
}
/* Ambient activity remains decorative. Only a real completed monitoring cycle
   triggers the outgoing/returning QRS deformation in the SAME SVG trace. */
.heartbeat.motion-active .heart-ring::after { animation:rg-heart-dots 17s linear infinite; }
.heartbeat.motion-active .heart-ring::before { animation:rg-heart-arc 22s linear infinite reverse; }
.heartbeat.motion-active .ecg .ecg-trace { animation:rg-ecg-breathe 5.5s ease-in-out infinite; }
@keyframes rg-ecg-breathe { 0%,100% {opacity:.84} 50% {opacity:1} }
@keyframes rg-heart-dots { to { transform:rotate(360deg); } }
@keyframes rg-heart-arc { to { transform:rotate(360deg); } }
.ecg { overflow:hidden; flex-shrink:0; }
.heartbeat .ecg .ecg-trace {
  stroke:var(--rg-signal);
  stroke-width:2.25;
  stroke-linecap:round;
  stroke-linejoin:round;
  opacity:.95;
  transition:opacity .3s ease, stroke .25s ease;
  filter:drop-shadow(0 0 3px var(--rg-signal-glow));
}
.heartbeat.no-signal .ecg .ecg-trace { opacity:.28; }
.heartbeat .ecg .ecg-turn {
  fill:var(--rg-signal);
  /* SVG's opacity attribute is driven by the JS turnaround flash. A CSS
     opacity:0 here would override the attribute and hide the flash. */
  pointer-events:none;
  filter:drop-shadow(0 0 4px var(--rg-signal-glow));
}
@media(prefers-reduced-motion:reduce) {
  .heartbeat .heart-ring::before,
  .heartbeat .heart-ring::after,
  .heartbeat .heart-ring.pulse,
  .heartbeat .heart-ring.pulse svg { animation:none!important; }
  .ecg .ecg-trace, .ecg .ecg-turn { filter:none; }
  .heartbeat .ecg .ecg-trace,
  .heartbeat.running .heart-ring svg { animation:none!important; }
}

.history-row .history-live-count {font-size:10px;color:#98dabc;font-weight:650;white-space:nowrap}
.history-row .history-live-count.pending {color:var(--amber)}
@keyframes history-check-arrived {0%{box-shadow:0 0 0 0 #91efbb88}45%{box-shadow:0 0 0 3px #91efbb88}100%{box-shadow:0 0 0 0 #91efbb00}}
.compact-heat .hcell.history-new {animation:history-check-arrived 1.1s ease-out}
@media(prefers-reduced-motion:reduce){.compact-heat .hcell.history-new{animation:none}}
.history-detail-summary{display:flex;gap:12px;flex-wrap:wrap;margin:16px 0}.history-detail-stat{background:#162b32;border:1px solid #304a51;border-radius:10px;padding:11px 15px;min-width:90px}.history-detail-stat strong{display:block;font-size:19px;color:#e4f3ef}.history-detail-stat span{font-size:11px;color:#93b5b9}.history-detail-heading{font-size:12px;font-weight:750;margin:15px 0 8px}.history-evaluations{display:grid;gap:7px;max-height:500px;overflow:auto}.history-evaluation{border:1px solid #30434b;border-left:3px solid #4ca883;border-radius:9px;background:#13262d;color:#e3efee}.history-evaluation.fail{border-left-color:#e99969;background:#2d2727}.history-evaluation.unknown{border-left-color:#83969b}.history-evaluation summary{cursor:pointer;padding:10px 12px;display:flex;align-items:center;gap:12px;font-size:12px}.history-evaluation summary::marker{content:''}.history-evaluation summary::-webkit-details-marker{display:none}.history-evaluation .history-time{font-family:ui-monospace,Consolas,monospace;color:#b1cbd1}.history-evaluation .history-result{font-size:10px;font-weight:800;letter-spacing:.4px;margin-left:auto}.history-evaluation.fail .history-result{color:#f0a578}.history-evaluation:not(.fail) .history-result{color:#6edeb4}.history-evaluation .history-reasons{margin:0 12px 12px;border-top:1px solid #48504e;padding-top:10px;color:#b3cbd0;font-size:11px;line-height:1.7}.history-evaluation .history-reason{margin:6px 0}.history-reason strong{color:#f0c3a1}.history-detail-note{font-size:11px;color:#8cacb4;line-height:1.55;margin-top:12px}

@media(prefers-reduced-motion:reduce) {
  .ecg .ecg-trace { transition:none; }
}


.manual-panel{border:1px solid #3b6570;background:linear-gradient(120deg,#172d34,#12232c);border-radius:14px;margin-bottom:20px;overflow:hidden;box-shadow:0 12px 30px #0002}
.manual-panel[hidden]{display:none!important}.manual-head{padding:17px 20px;border-bottom:1px solid #31515a;display:flex;justify-content:space-between;align-items:flex-start;gap:12px}.manual-head strong{font-size:15px;color:#f0f8f5}.manual-help{font-size:12px;color:#a0c2c0;margin-top:5px}.manual-content{padding:15px 20px}.manual-foot{border-top:1px solid #29434a;padding:11px 20px;font-size:11px;color:#8aaeb0}.manual-grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(160px,1fr));gap:9px}.manual-item{border:1px solid #36555b;background:#142b32;border-radius:9px;padding:11px}.manual-item strong{display:block;font-size:12px}.manual-item small{display:block;color:#9fbdc1;margin-top:5px;overflow-wrap:anywhere}.manual-status{font-weight:800;font-size:20px;margin:0 0 10px}.manual-log{margin-top:12px;max-height:290px;overflow:auto;border:1px solid #31515b;border-radius:9px}.manual-log details{border-bottom:1px solid #29434b;padding:9px 12px;font-size:12px}.manual-log details:last-child{border-bottom:0}.manual-log summary{cursor:pointer;color:#c5e8dd;font-weight:700}.manual-check{padding:8px 0 7px 10px;border-bottom:1px solid #223841;font-size:11px;overflow-wrap:anywhere}.manual-check:last-child{border:0}.manual-check .pass{color:#70e2b1}.manual-check .fail{color:#f7a677}.manual-inline-busy{display:inline-block;width:12px;height:12px;border-radius:50%;border:2px solid #527e77;border-top-color:#74f2bc;animation:rgmanual-spin .85s linear infinite;vertical-align:middle;margin-right:7px}@keyframes rgmanual-spin{to{transform:rotate(360deg)}}

/* ResolvGuard settings and backup resolver controls */
.rg-script-info{display:flex;flex-wrap:wrap;gap:24px}.rg-script-info div{display:flex;flex-direction:column;gap:3px}.rg-script-info strong{font-size:14px}#scriptUpdateFeedback.error{color:var(--red)}#scriptUpdateFeedback.success{color:var(--green)}#scriptInstall[hidden],#scriptReload[hidden]{display:none!important}
.rg-config-note{margin:2px 0 0;line-height:1.65}.rg-fields{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:13px 17px}.rg-fields label,.rg-setting-row label{font-size:12px;font-weight:700;color:#b5ced2;display:flex;flex-direction:column;gap:6px}.rg-input{width:100%;font:inherit;color:#ecf7f3;background:#0d1d25;border:1px solid #385660;border-radius:9px;padding:10px;min-width:0}.rg-input:focus-visible{outline:2px solid var(--green);outline-offset:1px}.rg-input:disabled{opacity:.6}.rg-actions{display:flex;gap:10px;align-items:center;flex-wrap:wrap;margin-top:16px}.rg-divider{border-top:1px solid var(--line);margin:20px 0}.rg-backup-row,.rg-setting-row{padding:14px 18px;border-bottom:1px solid #243c44;display:flex;align-items:center;justify-content:space-between;gap:15px}.rg-backup-row:last-child,.rg-setting-row:last-child{border-bottom:0}.rg-backup-info strong{font-size:13px;display:block}.rg-backup-info small{color:var(--sub);display:block;overflow-wrap:anywhere;margin-top:5px}.rg-setting-row .rg-control{display:flex;align-items:center;gap:9px}.rg-setting-row .rg-input{width:110px}.rg-configuration-status{position:sticky;bottom:10px;z-index:50;padding:13px 16px;margin-top:14px;border:1px solid #3c7260;border-radius:10px;background:#17352f;color:#c4ffe5;box-shadow:0 10px 22px #0006}.rg-configuration-status.error{border-color:#8d5a53;background:#3c2426;color:#ffd1c6}.rg-configuration-status[hidden]{display:none!important}@media(max-width:820px){.rg-fields{grid-template-columns:1fr}.rg-backup-row,.rg-setting-row{align-items:flex-start;flex-direction:column}.rg-setting-row .rg-control{width:100%}}

/* Settings help: the bubble is mounted outside cards so no ancestor clips it. */
.rg-setting-label-group{display:flex;align-items:center;gap:8px;min-width:0}
.rg-setting-label-group label{cursor:help;min-width:0}
.rg-help-trigger{flex:0 0 20px;width:20px;height:20px;display:inline-flex;align-items:center;justify-content:center;padding:0;border:1px solid #56847d;border-radius:50%;background:#1a3b3c;color:#bcefe2;font-size:12px;font-family:inherit;font-weight:800;line-height:1;cursor:help}
.rg-help-trigger:hover,.rg-help-trigger:focus-visible{background:#315e54;border-color:#8aebc0;color:#fff;outline:2px solid transparent;box-shadow:0 0 0 2px #8aebc078}
.rg-help-trigger[aria-expanded="true"]{background:#315e54;border-color:#8aebc0}
/* DNS Policy Approval is reviewed inline so it works in Merlin's tall iframe. */
.rg-policy-review{margin-top:14px;padding:15px;border:1px solid #355b60;border-radius:12px;background:#112830}
.rg-policy-review[hidden]{display:none!important}
.rg-policy-review h4{font-size:12px;margin:14px 0 6px;color:#b8e6d6}
.rg-policy-review ul{margin:5px 0 0 19px;padding:0;line-height:1.75;font-size:12px;color:#d1e2df}
.rg-policy-review li{overflow-wrap:anywhere}
.rg-policy-review .rg-policy-fingerprint{overflow-wrap:anywhere;font-family:monospace;color:#92b7bc;font-size:11px}
.rg-policy-consent{display:flex;align-items:flex-start;gap:10px;font-size:12px;line-height:1.5;margin:14px 0}
.rg-policy-consent input{margin-top:3px;flex-shrink:0}
.rg-policy-line{margin:8px 0;font-size:12px;color:#bbd4d0}
.rg-policy-alert{border-left:3px solid #e8b976;background:#40302158;padding:10px 12px;border-radius:6px;color:#f3d3a2}
.rg-settings-tooltip{position:fixed;z-index:1000;width:min(340px,calc(100vw - 24px));box-sizing:border-box;background:#193138;border:1px solid #689e93;border-radius:11px;box-shadow:0 14px 32px #000a;padding:14px 16px;color:#e8f5f1;font-size:12px;line-height:1.55;pointer-events:none}
.rg-settings-tooltip[hidden]{display:none!important}
.rg-settings-tooltip strong{display:block;color:#d4fff0;font-size:13px;margin-bottom:7px}
.rg-settings-tooltip p{margin:0 0 8px}
.rg-settings-tooltip .rg-tip-effect{color:#b7d3d2}
.rg-settings-tooltip .rg-tip-caution{color:#f0c69c;border-top:1px solid #426267;padding-top:8px;margin-top:9px}
@media(max-width:820px){.rg-setting-label-group{width:100%;justify-content:flex-start}}
/* The Unbound scope notice appears only in recursive mode. Give the History
   toolbar breathing room without changing spacing when the notice is hidden. */
#unboundHistoryNotice:not(.hidden) { margin-bottom:16px; }

.rg-control-row{display:flex;align-items:center;justify-content:space-between;gap:18px}.rg-control-row>div{flex:1}.rg-control-row strong{font-size:13px}.rg-control-row .desc{margin:5px 0}.rg-state-toggle{min-width:90px;flex-shrink:0}.rg-state-toggle[aria-checked="true"]{background:#194a3b;border-color:#51c49a;color:#acffdc}.rg-state-toggle[disabled]{opacity:.48}.rg-state-toggle[aria-checked="true"]:disabled{opacity:.75}.rg-check-row{display:flex;justify-content:space-between;align-items:center;gap:14px;padding:14px 20px;border-top:1px solid #274049}.rg-check-info{min-width:0}.rg-check-info strong{font-size:12px;overflow-wrap:anywhere}.rg-check-info small{display:block;color:#85a3ad;margin-top:5px;font-size:11px}.rg-check-row .rg-actions{margin:0;flex-shrink:0}#checkExactField[hidden]{display:none!important}@media(max-width:650px){.rg-check-row{align-items:flex-start;flex-direction:column}.rg-check-row .rg-actions{width:100%}.rg-control-row{align-items:flex-start;flex-direction:column}.rg-state-toggle{align-self:flex-end}}
</style>
<script>document.body.classList.add('rg-embedded');</script>
<div class="app">
<aside class="sidebar">
  <div class="logo"><div class="logo-mark"><svg viewBox="0 0 24 24" fill="none" stroke="#eafff4" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><path d="M12 2 4 5v6c0 5.2 3.2 8.9 8 11 4.8-2.1 8-5.8 8-11V5l-8-3Z"/><path d="M7 13h3l1.5-3 2 5 1.5-2H17"/></svg></div><div><div class="brand">ResolvGuard</div><div class="brand-sub">DNS observability</div></div></div>
  <div class="side-section">Workspace</div>
  <button class="nav active" data-tab="overview" aria-current="page"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><rect x="3" y="3" width="8" height="8" rx="1.5"/><rect x="13" y="3" width="8" height="5" rx="1.5"/><rect x="13" y="10" width="8" height="11" rx="1.5"/><rect x="3" y="13" width="8" height="8" rx="1.5"/></svg> Overview</button>
  <button class="nav" data-tab="history"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><path d="M3 3v18h18M6 17l5-6 4 3 6-8"/></svg> Health history</button>
  <button class="nav" data-tab="paths"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><circle cx="5" cy="12" r="3"/><circle cx="19" cy="5" r="3"/><circle cx="19" cy="19" r="3"/><path d="M8 12h5m0 0 3-5m-3 5 3 5"/></svg> DNS paths & exceptions</button>
  <button class="nav" data-tab="backups"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><circle cx="6" cy="12" r="3"/><circle cx="18" cy="6" r="3"/><circle cx="18" cy="18" r="3"/><path d="M9 12h6m-1-4 2-2m-2 10 2 2"/></svg> Backup &amp; Alternate Resolvers</button>
  <button class="nav" data-tab="checks"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><path d="M5 5h14M5 12h14M5 19h14"/><circle cx="9" cy="5" r="2"/><circle cx="15" cy="12" r="2"/><circle cx="9" cy="19" r="2"/></svg> DNS Health Checks</button>
  <button class="nav" data-tab="settings"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><circle cx="12" cy="12" r="3"/><path d="M12 2v3m0 14v3M4 4l2.2 2.2M17.8 17.8 20 20M2 12h3m14 0h3M4 20l2.2-2.2M17.8 6.2 20 4"/></svg> Settings</button>
  <div class="side-bottom"><div class="small-pill"><span class="dot"></span> DNS monitoring</div><div class="small-note">Scheduled monitoring snapshots<br>Optional read-only live checks<br>Primary WAN DNS stays in ASUS settings</div></div>
</aside>
<main class="main">
  <div class="tabs-mobile"><button class="m-tab active" data-tab="overview">Overview</button><button class="m-tab" data-tab="history">History</button><button class="m-tab" data-tab="paths">DNS Paths</button><button class="m-tab" data-tab="backups">Backups</button><button class="m-tab" data-tab="checks">Health Checks</button><button class="m-tab" data-tab="settings">Settings</button></div>
  <header class="top"><div><div class="eyebrow">Intelligent DNS monitoring</div><h1 class="page-title" id="pageTitle">Dashboard overview</h1><div class="desc" id="pageDesc">Your DNS reliability, clearly visible.</div></div><div class="top-tools"><span class="tag demo" id="feedStatus">CONNECTING...</span><button class="btn primary" id="runHealthCheck"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><path d="M12 3v18M3 12h18"/></svg> Run Health Check</button></div></header>
  <section class="manual-panel" id="manualPanel" hidden aria-live="polite">
    <div class="manual-head"><div><strong id="manualTitle">Manual health check</strong><div class="manual-help" id="manualSummary">A separate, read-only authenticated DoT policy evaluation.</div></div><button type="button" class="inspector-close" id="manualClose" aria-label="Close manual health-check results">×</button></div>
    <div class="manual-content" id="manualResults"></div>
    <div class="manual-foot">Manual observations do not change the active WAN pool, scheduled heartbeat, or reliability history.</div>
  </section>

  <section id="overview" class="tab active">
    <div class="hero" id="hero"><div><div class="hero-kicker"><span class="dot" id="heroDot"></span><span id="heroKicker">Monitoring status unknown</span></div><h2 id="heroHeading">Connecting to ResolvGuard…</h2><p id="heroText">Waiting for a completed scheduled DNS health check.</p><div class="hero-meta"><span id="poolPill">Active pool: unknown</span><span id="modePill">Mode unknown</span></div></div>
      <div class="heartbeat no-signal" id="heartbeat"><div class="heart-ring" id="heartRing"><svg viewBox="0 0 64 64" fill="none" stroke="currentColor" stroke-width="3" stroke-linecap="round" stroke-linejoin="round"><path d="M32 54C19 45 9 36 9 23a12 12 0 0 1 22-6 12 12 0 0 1 22 6c0 13-10 22-21 31Z"/><path d="M16 30h10l5-11 7 22 5-11h5"/></svg></div><div class="heart-copy"><div class="heart-detail" id="heartLabel">Awaiting checks</div><small id="heartSub">Waiting for scheduled check</small></div><svg class="ecg" id="ecgWave" viewBox="0 0 185 35" aria-hidden="true" focusable="false"><path id="ecgTrace" class="ecg-trace" d="M0 17.5 H185" /><circle id="ecgTurn" class="ecg-turn" cx="183" cy="17.5" r="2.4" opacity="0" /></svg></div>
    </div>
    <div class="note hidden" id="unboundOverviewNotice" role="status" style="margin-top:12px"><strong>Recursive Unbound currently handles LAN DNS.</strong> ResolvGuard's DoT checks are separate, and WAN failover is disabled in recursive mode. To use ResolvGuard's DoT failover, select Unbound Manager's <strong>Integrate with Stubby</strong> option.</div>
    <div class="section-head"><h3 id="overviewMetricsHeading">Network health at a glance</h3><div class="hint">Scheduled monitoring · Manual checks are independent</div></div>
    <div class="stats">
      <div class="stat"><div class="stat-label" id="statResolversLabel">Preferred resolvers</div><div class="stat-val green" id="statResolvers">—</div><div class="stat-sub" id="statResolversSub">Reachable and policy-compliant</div></div>
      <div class="stat"><div class="stat-label" id="statPoliciesLabel">DNS probe results</div><div class="stat-val" id="statPolicies">—</div><div class="stat-sub" id="statPoliciesDescription">Passed / total attempts · latest cycle</div></div>
      <div class="stat"><div class="stat-label" id="statPoolLabel">Active production pool</div><div class="stat-val" id="statPool" style="font-size:23px">unknown</div><div class="stat-sub" id="statPoolSub">WAN DNS configuration</div></div>
      <div class="stat"><div class="stat-label">Next scheduled cycle</div><div class="stat-val" id="statCountdown">—</div><div class="stat-sub" id="statSeq">No completed check yet</div></div>
    </div>
    <div class="section-head"><h3 id="resolverViewHeading">Live resolver view</h3><button class="text-link" data-tab="history">Explore full history →</button></div>
    <div class="card" id="activePoolCard" hidden style="margin-bottom:15px">
      <div class="card-head"><div><div class="card-title" id="activePoolTitle">Active production DNS resolvers</div><div class="card-sub" id="activePoolDescription">Verified membership of the current WAN DNS pool</div></div><span class="small-pill" id="activePoolCount">—</span></div>
      <div id="activeResolverList"></div>
      <div class="card-pad" style="padding-top:10px"><div class="note">Active membership comes from the verified production WAN DNS rulelist. PASS/FAIL refers to direct authenticated DNS observations in the latest completed cycle, not individual LAN query routing.</div></div>
    </div>
    <div class="two-col">
      <div class="card"><div class="card-head"><div><div class="card-title" id="preferredResolversTitle">Preferred DNS resolvers</div><div class="card-sub">Tap a resolver for authentication and policy details</div></div><div class="small-pill" id="preferredCount">— healthy</div></div><div id="resolverList"></div><div class="card-pad" style="padding-top:10px"><div class="note" id="resolverScopeNote">These are <strong>direct authenticated DoT probes</strong>. Production LAN DNS still uses DNSMasq → Stubby by default.</div></div></div>
      <div class="card"><div class="card-head"><div><div class="card-title">Recent activity</div><div class="card-sub" id="recentActivityDescription">Actual completed failover and recovery events</div></div><button class="text-link" data-tab="history">All events →</button></div><div class="feed" id="eventFeed"></div></div>
    </div>
    <div class="section-head"><h3>Quick reliability history</h3><span class="hint">Last 24 hours · 30-minute segments · live check counts</span></div>
    <div class="card"><div class="card-head"><div><div class="card-title">Health by resolver</div><div class="card-sub">The rightmost segment fills as completed checks are recorded; hover or click for exact counts</div></div><div class="legend"><span><i class="square" style="background:#3e9b78"></i>Passed</span><span><i class="square" style="background:#e99969"></i>Failed</span><span><i class="square" style="background:#395058"></i>No observation</span></div></div><div class="history-rows" id="overviewHeat"></div><div class="timeline"><span>24 hours ago</span><span>12 hours ago</span><span>Now</span></div></div>
  </section>

  <section id="history" class="tab">
    <div class="note hidden" id="unboundHistoryNotice" role="status">This history tracks external DoT resolvers, not recursive Unbound DNS.</div>
    <div class="section-head" style="margin-top:0"><h3>Reliability across time</h3><div class="toolbar"><label for="period">Time period</label><select id="period" class="select"><option value="24">Last 24 hours</option><option value="7">Last 7 days</option></select></div></div>
    <div class="metrics-strip"><div class="stat"><div class="stat-label">Recent observations</div><div class="mini-value" id="histObservations">192</div><div class="stat-sub">Resolver evaluations from retained RAM history</div></div><div class="stat"><div class="stat-label">Preferred endpoints</div><div class="mini-value" id="histPreferred">—</div><div class="stat-sub">Independently checked</div></div><div class="stat"><div class="stat-label">Live data source</div><div class="mini-value amber" style="font-size:18px">Live feed</div><div class="stat-sub">Volatile history; resets on reboot</div></div></div>
    <div class="section-head"><h3>Resolver health timeline</h3><div class="legend"><span><i class="square" style="background:#3e9b78"></i>Passed</span><span><i class="square" style="background:#e99969"></i>Failed</span><span><i class="square" style="background:#395058"></i>Unknown</span></div></div>
    <div class="card"><div class="card-head"><div><div class="card-title">Historical resolver evaluations</div><div class="card-sub">Select a 30-minute or 1-hour interval for exact check times and retained failure details</div></div><span class="tag">Live timeline</span></div><div class="history-rows" id="fullHeat"></div><div class="timeline" id="histAxis"><span>24 hours ago</span><span>12 hours ago</span><span>Now</span></div></div>
    <div class="section-head"><h3>Selected interval details</h3></div>
    <div class="card card-pad" id="selectedInterval" aria-live="polite"><div class="desc">Choose a timeline segment to see individual resolver evaluations, their exact completion times, and available policy-failure evidence.</div></div>
    <div class="section-head"><h3>Failover & recovery events</h3><div class="event-legend" aria-label="Event colours"><span><i style="--rg-legend:var(--green)"></i>Restored</span><span><i style="--rg-legend:var(--amber)"></i>Filtered / warning</span><span><i style="--rg-legend:var(--red)"></i>Backup / critical</span><span><i style="--rg-legend:var(--blue)"></i>Info</span></div></div>
    <div class="card"><div id="historyEvents" class="feed"></div></div>
  </section>

  <section id="paths" class="tab">
    <div class="section-head" style="margin-top:0"><h3 id="pathSectionTitle">Production DNS path</h3><span class="small-pill" id="pathPoolBadge">Pool: unknown</span></div>
    <div class="card">
      <div class="card-head"><div><div class="card-title" id="pathRouteTitle">LAN → DNSMasq → Stubby → DoT upstream</div><div class="card-sub" id="pathRouteDescription">Configured forwarding route · selected WAN pool</div></div><span class="tag" id="pathFeedBadge">Loading</span></div>
      <div class="path-flow" id="pathFlow">
        <div class="path-node"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><rect x="2" y="4" width="20" height="14" rx="2"/><path d="M8 22h8m-4-4v4"/></svg><strong>LAN query</strong><small>To router DNS</small></div><div class="flow-arrow" id="pathLanArrow">→</div>
        <div class="path-node" id="pathDnsmasqNode"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><rect x="3" y="2" width="18" height="8" rx="2"/><rect x="3" y="14" width="18" height="8" rx="2"/><path d="M7 6h.01M7 18h.01"/></svg><strong>DNSMasq</strong><small id="pathDnsmasqDetail">Checking default route</small><small class="hidden" id="pathScopedSummary"></small></div>
        <div class="path-fork hidden" id="pathFork" aria-hidden="true"></div>
        <div class="path-lanes">
          <div class="path-default-lane">
            <div class="path-lane-label hidden" id="pathDefaultLabel">Default DNS</div>
            <div class="flow-arrow" id="pathDnsmasqArrow">→</div>
            <div class="path-node hidden" id="pathUnboundNode"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><path d="M4 5h16v14H4zM8 9h8M8 13h8"/></svg><strong>Unbound</strong><small id="pathUnboundDetail">Configuration unknown</small></div><div class="flow-arrow hidden" id="pathUnboundArrow">→</div>
            <div class="path-node" id="pathStubbyNode"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><path d="M12 2 4 5v6c0 5 3.5 9 8 11 4.5-2 8-6 8-11V5l-8-3Z"/><path d="M9 12l2 2 4-4"/></svg><strong>Stubby</strong><small id="pathStubbyDetail">Checking Strict DoT</small></div><div class="flow-arrow" id="pathStubbyArrow">→</div>
            <div class="path-node" id="pathWanNode"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><circle cx="12" cy="12" r="9"/><path d="M3 12h18M12 3c-4 5-4 13 0 18M12 3c4 5 4 13 0 18"/></svg><strong id="pathWanName">WAN pool</strong><small id="pathWanDetail">Membership unknown</small></div>
          </div>
          <div class="path-scoped-lane hidden" id="pathScopedLane">
            <div class="path-lane-label">Scoped DNS</div>
            <div class="path-node"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><path d="M4 4v8m0 0h12m-12 0v8m12-12 4 4-4 4"/></svg><strong>Conditional forwarding</strong><small id="pathScopedZones"></small><small>Only matching domain queries</small></div>
            <div class="flow-arrow" aria-hidden="true">→</div>
            <div class="path-node"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><rect x="3" y="2" width="18" height="8" rx="2"/><rect x="3" y="14" width="18" height="8" rx="2"/><path d="M7 6h.01M7 18h.01"/></svg><strong>Scoped upstreams</strong><div class="path-scoped-endpoints" id="pathScopedEndpoints"></div><small>Configured destinations · not probed</small></div>
          </div>
        </div>
      </div>
      <div class="path-verification" id="pathVerification" aria-live="polite"></div>
      <div class="card-pad hidden" id="unboundPathNotice" style="padding-top:0" role="status"><div class="note">WAN failover is disabled in recursive mode. To use ResolvGuard's monitored DoT path, select Unbound Manager's <strong>Integrate with Stubby</strong> option.</div></div>
      <div class="card-pad hidden" id="pathSafetyNotice" style="padding-top:0" role="status"><div class="note amber-note">The default route is configured, but the separate strict LAN forwarding readiness check is not passing. This display does not authorize WAN failover.</div></div>
      <div class="card-pad" style="padding-top:0"><div class="note">These checks describe configuration, not actual LAN query traffic. Scoped forwarding rules may use a different upstream.</div></div>
    </div>
    <div class="section-head"><h3>Domain-scoped exceptions</h3><span class="small-pill" id="pathExceptionCount">Checking…</span></div>
    <div class="card path-exceptions">
      <div class="card-head"><div><div class="card-title" id="pathExceptionTitle">DNSMasq conditional forwarding</div><div class="card-sub" id="pathExceptionSource">Active primary DNSMasq configuration and upstream files</div></div></div>
      <div id="exceptionList"></div>
      <div class="card-pad" style="padding-top:9px"><p class="desc" id="pathExceptionNote"></p></div>
    </div>
  </section>
  <section id="backups" class="tab">
    <div class="section-head" style="margin-top:0"><h3>Backup &amp; Alternate Resolvers</h3><span class="hint">ResolvGuard-managed encrypted DNS backups</span></div>
    <div class="note rg-config-note">Primary/preferred DNS is configured through <strong>ASUS WAN → Internet Connection → DNS Privacy Protocol</strong>, not here. These backup endpoints are used only according to ResolvGuard's approved failover policy. Editing backup configuration may require renewed policy approval.</div>
    <div class="card" style="margin-top:16px">
      <div class="card-head"><div><div class="card-title">Configured backup resolvers</div><div class="card-sub">Configured endpoints are not assumed healthy until independently checked</div></div><div style="display:flex;gap:8px;flex-wrap:wrap"><span class="small-pill" id="backupPoolState">Pool: unknown</span><span class="small-pill" id="backupCount">—</span></div></div>
      <div id="backupRows"><div class="empty">Loading configuration…</div></div>
      <div class="card-pad" id="backupGroups" style="border-top:1px solid var(--line)"></div>
    </div>
    <div class="card" style="margin-top:18px">
      <div class="card-head"><div><div class="card-title">Add or edit a backup resolver</div><div class="card-sub">Validated IPv4/IPv6 address, TLS hostname and port; existing IDs cannot be renamed</div></div><button type="button" class="btn" id="backupReset">Clear</button></div>
      <div class="card-pad">
        <div class="rg-fields">
          <label>Resolver ID <input class="rg-input" id="backupId" maxlength="32" placeholder="backup1" autocomplete="off"></label>
          <label>DNS IP address <input class="rg-input" id="backupIp" maxlength="48" placeholder="1.1.1.2" autocomplete="off"></label>
          <label>Verified TLS hostname <input class="rg-input" id="backupTls" maxlength="120" placeholder="security.cloudflare-dns.com" autocomplete="off"></label>
          <label>TLS port <input class="rg-input" id="backupPort" type="number" min="1" max="65535" value="853"></label>
        </div>
        <div class="rg-actions"><button type="button" class="btn primary" id="backupSave" disabled>Save resolver</button><span class="hint" id="backupMode">Add new resolver</span></div>
        <div class="rg-divider"></div>
        <div class="card-title">Add a preset pair</div><p class="desc">Presets use the same checks and all-or-nothing configuration transaction as SSH.</p>
        <div class="rg-actions"><button type="button" class="btn rg-preset" data-preset="GO" disabled>Google</button><button type="button" class="btn rg-preset" data-preset="CS" disabled>Cloudflare Security</button><button type="button" class="btn rg-preset" data-preset="QS" disabled>Quad9 Security</button></div>
      </div>
    </div>
  </section>
  <section id="checks" class="tab">
    <div class="section-head" style="margin-top:0"><h3>DNS Health Checks</h3><span class="hint" id="checkRulesCount">Configured DNS answer validation rules</span></div>
    <div class="note rg-config-note">Rules are evaluated through independent authenticated DNS-over-TLS queries. Changing them requires renewed policy approval before automatic WAN DNS switching can continue. The router validates every edit and restores the old configuration if validation fails.</div>
    <div class="card" id="rgDNSSECCard" style="margin-top:16px">
      <div class="card-head"><div><div class="card-title">DNSSEC validation diagnostics</div><div class="card-sub">On-demand authenticated DoT checks · observational only</div></div><button type="button" class="btn primary" id="runDNSSEC">Run DNSSEC Diagnostics</button></div>
      <div class="card-pad">
        <p class="desc">For each configured resolver: signed <code>cloudflare.com</code> must return NOERROR + AD + A, deliberately broken <code>dnssec-failed.org</code> must return SERVFAIL, and its CD bypass must return NOERROR + CD + A. The deliberate SERVFAIL is a <strong>PASS</strong>.</p>
        <p class="desc">Results are separate from DNS policy checks and never change WAN DNS, scheduled monitoring, policy approval, health history or automatic failover.</p>
        <p id="dnssecSummary" class="desc" role="status" aria-live="polite">No DNSSEC diagnostics have been loaded yet.</p>
        <div id="dnssecResults" aria-live="polite"></div>
      </div>
    </div>
    <div class="card" style="margin-top:16px">
      <div class="card-head"><div><div class="card-title">Configured health checks</div><div class="card-sub">Hostname + record type uniquely identify a rule</div></div></div>
      <div id="checkRows"><div class="empty">Loading health checks…</div></div>
    </div>
    <div class="card" style="margin-top:18px">
      <div class="card-head"><div><div class="card-title" id="checkEditorTitle">Add a DNS health check</div><div class="card-sub">To rename a hostname or record type, remove the old rule and add a new one.</div></div><button type="button" class="btn" id="checkReset">Clear</button></div>
      <div class="card-pad">
        <div class="rg-fields">
          <label>DNS hostname<input class="rg-input" id="checkHost" maxlength="253" placeholder="a.root-servers.net" autocomplete="off"></label>
          <label>Record type<select class="rg-input" id="checkType"><option value="A">A</option><option value="AAAA">AAAA</option><option value="AFSDB">AFSDB</option><option value="APL">APL</option><option value="CAA">CAA</option><option value="CDNSKEY">CDNSKEY</option><option value="CDS">CDS</option><option value="CERT">CERT</option><option value="CNAME">CNAME</option><option value="CSYNC">CSYNC</option><option value="DHCID">DHCID</option><option value="DNAME">DNAME</option><option value="DNSKEY">DNSKEY</option><option value="DS">DS</option><option value="HINFO">HINFO</option><option value="HIP">HIP</option><option value="HTTPS">HTTPS</option><option value="IPSECKEY">IPSECKEY</option><option value="KX">KX</option><option value="LOC">LOC</option><option value="MX">MX</option><option value="NAPTR">NAPTR</option><option value="NS">NS</option><option value="NSEC">NSEC</option><option value="NSEC3">NSEC3</option><option value="NSEC3PARAM">NSEC3PARAM</option><option value="OPENPGPKEY">OPENPGPKEY</option><option value="PTR">PTR</option><option value="RP">RP</option><option value="RRSIG">RRSIG</option><option value="SMIMEA">SMIMEA</option><option value="SOA">SOA</option><option value="SPF">SPF</option><option value="SRV">SRV</option><option value="SSHFP">SSHFP</option><option value="SVCB">SVCB</option><option value="TLSA">TLSA</option><option value="TXT">TXT</option><option value="URI">URI</option><option value="ZONEMD">ZONEMD</option></select></label>
          <label>Expected response code<input class="rg-input" id="checkRcode" maxlength="32" value="NOERROR" autocomplete="off"></label>
          <label>Expected answer count<select class="rg-input" id="checkCountMode"><option value="AT_LEAST_1">At least one</option><option value="ANY">Any answer count</option><option value="EXACT">Exact number</option></select></label>
          <label id="checkExactField" hidden>Exact answer count<input class="rg-input" id="checkExact" type="number" min="0" max="9999" value="1"></label>
          <label>Expected record data<input class="rg-input" id="checkExpected" maxlength="200" value="-" placeholder="- (ignore specific answer)"></label>
        </div>
        <p class="desc">Choose a recognized DNS record type (A/AAAA for normal address checks). Use <code>-</code> to ignore specific record data. If an earlier version saved an unsupported type, select Repair to correct it transactionally. Any change may require policy reapproval.</p>
        <div class="rg-actions"><button type="button" class="btn primary" id="checkSave" disabled>Save health check</button><span class="hint" id="checkEditorMode">Add new rule</span></div>
      </div>
    </div>
  </section>
  <section id="settings" class="tab">
    <div class="section-head" style="margin-top:0"><h3>ResolvGuard settings</h3></div>
    <div class="note rg-config-note">These settings govern ResolvGuard's monitoring behavior.</div>
    <div class="card" style="margin-top:16px">
      <div class="card-head"><div><div class="card-title">Script Maintenance</div><div class="card-sub">Check the selected ResolvGuard channel before installing</div></div></div>
      <div class="card-pad">
        <div class="rg-script-info"><div><span class="hint">Installed version</span><strong id="scriptInstalled">Loading…</strong></div><div><span class="hint">Update channel</span><strong id="scriptChannel">—</strong></div></div>
        <div class="rg-actions"><button type="button" class="btn" id="scriptCheck" disabled>Check for Updates</button><button type="button" class="btn primary" id="scriptInstall" hidden disabled>Update Now</button><button type="button" class="btn" id="scriptReload" hidden>Reload WebUI</button></div>
        <p class="desc" id="scriptUpdateFeedback" role="status" aria-live="polite">No update check performed.</p>
      </div>
    </div>
    <div class="card" style="margin-top:16px" id="rgPolicyCard">
      <div class="card-head"><div><div class="card-title">DNS Policy Approval</div><div class="card-sub">Review and authorize the exact WAN DoT switching policy</div></div></div>
      <div class="card-pad">
        <p class="rg-policy-line">Approval: <strong id="rgPolicyState">Loading…</strong></p>
        <p class="desc" id="rgPolicyMessage">Changes to preferred WAN DNS, health checks, backups, or thresholds require a new approval before automatic switching.</p>
        <div class="rg-actions"><button type="button" class="btn" id="rgPolicyReview" disabled>Review Policy</button></div>
        <div class="rg-policy-review" id="rgPolicyPanel" hidden>
          <strong>Review the current DNS policy</strong>
          <p class="desc">This authorizes ResolvGuard to change Merlin WAN DNS automatically when monitoring and failover are enabled. It does not change your DNS configuration during approval.</p>
          <h4>Preferred WAN DoT resolvers</h4><ul id="rgPolicyPreferred"></ul>
          <h4>Alternate DNS providers</h4><ul id="rgPolicyAlternates"></ul>
          <details><summary>Exact preferred WAN DoT list and integration paths</summary><pre id="rgPolicyRaw" style="white-space:pre-wrap;overflow-wrap:anywhere;font-size:11px"></pre></details>
          <h4>DNS answer validation rules</h4><ul id="rgPolicyChecks"></ul>
          <h4>Monitoring and recovery controls</h4><ul id="rgPolicyThresholds"></ul>
          <p class="rg-policy-line" id="rgPolicySafetyNotice"></p>
          <p class="rg-policy-fingerprint" id="rgPolicyFingerprint"></p>
          <label class="rg-policy-consent"><input type="checkbox" id="rgPolicyConsent"> <span>I have reviewed these DNS providers and health checks and authorize automatic WAN DNS switching under this policy.</span></label>
          <div class="rg-actions"><button type="button" class="btn primary" id="rgPolicyApprove" disabled>Approve Reviewed Policy</button><button type="button" class="btn" id="rgPolicyCancel">Cancel</button></div>
          <p id="rgPolicyFeedback" class="desc" role="status" aria-live="polite"></p>
        </div>
      </div>
    </div>
    <div class="card" id="rgMonitoringProtection" style="margin-top:16px">
      <div class="card-head"><div><div class="card-title">Monitoring &amp; Protection</div><div class="card-sub">Recurring checks and authorization to change WAN DNS automatically</div></div></div>
      <div class="card-pad">
        <div class="rg-control-row"><div><strong>Recurring DNS Monitoring</strong><p class="desc">Run scheduled DNS health checks. Turning this off also disables automatic failover.</p></div><button type="button" class="btn rg-state-toggle" role="switch" aria-checked="false" id="rgMonitoringToggle" disabled>OFF</button></div>
        <div class="rg-divider"></div>
        <div class="rg-control-row"><div><strong>Automatic DNS Failover</strong><p class="desc" id="rgFailoverExplanation">Allow approved WAN DNS recovery only after the policy and DNS path pass safety checks.</p></div><button type="button" class="btn rg-state-toggle" role="switch" aria-checked="false" id="rgFailoverToggle" disabled>OFF</button></div>
        <p class="desc" id="rgProtectionNotice">Policy approval and a verified supported Strict DoT forwarding path are required to enable automatic failover.</p>
      </div>
    </div>
    <div class="card" style="margin-top:16px">
      <div class="card-head"><div><div class="card-title">Monitoring &amp; health-check parameters</div><div class="card-sub" id="settingsSummary">Loading saved configuration…</div></div></div>
      <div id="settingsRows"></div>
    </div>
  </section>
  <div class="rg-configuration-status" id="configFeedback" role="status" aria-live="polite" hidden></div>
  <footer class="footer"><span>ResolvGuard dashboard · By ExtremeFiretop</span><span>Heartbeat follows completed scheduled cycles · History stored in /tmp</span></footer>
</main>
</div>
<div id="rgSettingTooltip" class="rg-settings-tooltip" role="tooltip" hidden><strong id="rgTipTitle"></strong><p id="rgTipSummary"></p><p class="rg-tip-effect" id="rgTipEffect"></p><div class="rg-tip-caution" id="rgTipCaution"></div></div>
<div id="inspectBackdrop" class="inspector-backdrop" tabindex="-1"></div>
<aside class="inspector" id="inspector" aria-label="Resolver details" aria-hidden="true" role="dialog" aria-modal="true"><button id="inspectorClose" class="inspector-close" aria-label="Close">×</button><div class="eyebrow">Resolver inspector</div><div id="inspectContent"></div></aside>
<script>
/* ResolvGuard monitoring and authenticated configuration UI. */
(() => {
  'use strict';
  const $ = id => document.getElementById(id);
  const esc = s => String(s ?? '').replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
  const fmtTime = v => {const d=Date.parse(v||'');return Number.isFinite(d)?new Date(d).toLocaleString():'No completed check';};
  // UTC is retained for arithmetic; local wall-clock times come from the router.
  // Display the router's clock without its offset; never use the viewer's time zone.
  function routerTimeLabel(stamp,short=false){
    const t=String(stamp||'');
    if(/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}[+-]\d{4}$/.test(t))
      return short?t.slice(11,19):t.slice(0,10)+' '+t.slice(11,19);
    return '';
  }
  function eventTimeLabel(event,short=false){
    return routerTimeLabel(event?.routerAt,short)||String(event?.at||'Unknown').replace('T',' ').replace(/Z$/,' UTC');
  }
  const since = v => {const d=Date.parse(v||'');if(!Number.isFinite(d))return 'No completed check';const sec=Math.max(0,Math.floor((Date.now()-d)/1000));return sec<60?sec+' seconds ago':Math.floor(sec/60)+' min ago';};
  const dnssecState={busy:false,polling:null,requestedAt:0,previousId:'',runId:'',loaded:false};
  const state={tab:'overview',period:'24',snapshot:null,history:[],lastEnd:'',lastFetch:0,polling:false,feedConnected:false,historyPending:'',historyBaseline:'',historyAttempts:0,historyAdvanced:false,manualBusy:false,manualPolling:null,manualPreviousId:'',manualRequestedAt:0,manualRunId:'',config:null,configBusy:false,configFresh:false,configLoading:false,editingBackupId:'',historySelection:0,detailCache:null,updateBusy:false,updateVersion:'',updateBuild:'',updateAvailable:false};
  const hasRealChecks = d => (d?.resolvers||[]).some(r => r.policyPass+r.policyFail>0);
  function isStale(d){if(!d?.lastEnd)return true;const ms=Date.parse(d.lastEnd);return !Number.isFinite(ms)||Date.now()-ms>Math.max(150000,(d.scheduleMinutes||1)*150000);}
  function pref(d){return (d?.resolvers||[]).filter(r=>/^wan[0-9]+$/.test(r.id));}
  function recursiveUnbound(d){
    return state.feedConnected && !!d && !isStale(d) &&
      d.unboundDetected===true &&
      (d.unboundRoute==='dnsmasq'||d.unboundRoute==='direct') &&
      d.unboundUpstream==='recursive';
  }
  // Only observed DNS answers establish working service. An active pool name
  // or configured backup address never counts as a successful DNS response.
  function topState(d){
    if(!d)return {title:'Connecting to ResolvGuard…',detail:'Waiting for the first status snapshot.',status:'unknown'};
    if(d.pendingTransaction||d.recoveryHold)return {title:'Critical — DNS recovery requires attention.',detail:'A pending transaction or recovery hold exists. Check SSH technical status before making changes.',status:'critical'};
    // Operating mode is a separately published configuration fact, not a DNS
    // health result. An old policy hold must not masquerade as current status.
    if(d.mode==='inactive')return {title:'Monitoring is inactive.',detail:'Scheduled DNS checks and automatic WAN switching are disabled. Results below are from the last completed check, not current DNS health.',status:'unknown'};
    if(isStale(d))return {title:'Monitoring data is stale.',detail:'No recent completed health evaluation is available. This is not a passing result.',status:'unknown'};
    if(d.mode==='hold')return {title:'Policy safety hold — automatic failover suspended.',detail:'The approved DNS policy no longer matches the configured providers or settings, or authorization could not be verified. Scheduled DNS checks continue, but unattended WAN switching is blocked. Review and approve the current DNS policy in Settings before restoring failover.',status:'critical'};
    if(!hasRealChecks(d))return {title:'Waiting for health results.',detail:'The latest completed cycle had no DNS policy observations.',status:'unknown'};
    const p=pref(d), n=p.filter(r=>r.state==='ok').length;
    const allPreferredHealthy=p.length>0&&n===p.length;
    const allPreferredFailed=p.length>0&&p.every(r=>r.state==='fail');
    const somePreferredFailed=p.some(r=>r.state==='fail');
    if(recursiveUnbound(d)){
      const status=allPreferredHealthy?'healthy':allPreferredFailed?'critical':
        n>0&&somePreferredFailed?'degraded':'unknown';
      const title=status==='healthy'?'External DoT checks are healthy.':
        status==='degraded'?'External DoT checks are degraded.':
        status==='critical'?'External DoT checks are failing.':'External DoT results are incomplete.';
      return {title,detail:`${n} of ${p.length} preferred DoT resolvers passed the latest scheduled check. Recursive Unbound was not tested.`,status};
    }
    const pool=String(d.pool||'');
    if(/^(?:backup|wanpool)[0-9]+$/.test(pool)){
      const active=d.activePoolVerified===true&&Array.isArray(d.activeResolvers)?d.activeResolvers:[];
      const passing=active.filter(r=>r.state==='ok').length;
      if(passing>0)return {
        title:n>0?'Backup DNS active — preferred recovery in progress.':'Backup DNS active — preferred resolvers unavailable.',
        detail:`${passing} of ${active.length} verified active backup resolvers passed. ${n} of ${p.length} preferred resolvers passed their latest checks. Production is operating on ${pool}.`,
        status:'degraded'
      };
      return {title:'Critical — backup DNS has no verified healthy resolver.',
        detail:d.activePoolVerified===true?
          `Backup pool ${pool} is active, but none of its ${active.length} members passed the latest DNS checks. A working production DNS path is not confirmed.`:
          `Backup pool ${pool} is recorded as active, but its WAN membership could not be verified. A working production DNS path is not confirmed.`,
        status:'critical'};
    }
    if(/^filtered[12]$/.test(pool)){
      const active=d.activePoolVerified===true&&Array.isArray(d.activeResolvers)?d.activeResolvers:[];
      const passing=active.filter(r=>r.state==='ok').length;
      if(passing>0)return {title:'Preferred DNS degraded — healthy resolvers remain.',
        detail:`${passing} of ${active.length} verified filtered-pool resolvers passed. ${n} of ${p.length} preferred resolvers passed; production is using ${pool}.`,status:'degraded'};
      return {title:'Critical — filtered DNS pool has no verified healthy resolver.',
        detail:`Pool ${pool} is selected, but no verified active resolver passed its latest DNS checks. A working production DNS path is not confirmed.`,status:'critical'};
    }
    if(pool!=='preferred')return {title:'Production DNS pool is unverified.',detail:'ResolvGuard cannot identify the current production DNS pool. Check SSH technical status.',status:'unknown'};
    if(allPreferredHealthy)return {title:'All preferred DNS resolvers are healthy.',detail:`All ${p.length} preferred resolvers passed the latest scheduled health check.`,status:'healthy'};
    if(n>0&&somePreferredFailed)return {title:'Preferred DNS degraded — healthy resolvers remain.',detail:`${n} of ${p.length} preferred resolvers passed. Refer to the detailed checks and event history.`,status:'degraded'};
    if(allPreferredFailed)return {title:'Critical — no healthy DNS resolvers confirmed.',detail:`All ${p.length} preferred resolvers failed their latest checks, and no verified healthy backup is active. Cached DNS replies may still work, but upstream resolution is not confirmed.`,status:'critical'};
    return {title:'DNS health is not fully verified.',detail:'Some enrolled resolvers were not observed in the last completed cycle.',status:'unknown'};
  }
  // One sampled ECG waveform for both directions, using the same QRS shape
  // and one visible stroke. A completed scheduled cycle starts the entire
  // out-and-back replay; it does not imply a new DNS request is in flight.
  const waveform=(() => {
    const path=$('ecgTrace'), turn=$('ecgTurn'), svg=$('ecgWave');
    const reduced=window.matchMedia('(prefers-reduced-motion: reduce)');
    let width=185; // SVG user units follow its measured CSS width.
    const midpoint=17.5, outboundMs=1450, returnMs=1550;
    const duration=outboundMs+returnMs;
    let running=false, displayed=true, frame=0, beatAt=-Infinity, frozenAt=0;
    const gaussian=(x,sigma)=>Math.exp(-0.5*(x/sigma)*(x/sigma));
    function trace(t){
      const sec=t/1000;
      const elapsed=t-beatAt;
      const beating=Number.isFinite(elapsed)&&elapsed>=0&&elapsed<duration;
      const returning=beating&&elapsed>=outboundMs;
      // Travel slightly beyond both ends to let the single waveform enter
      // and leave naturally; reverse direction at the far edge.
      const span=width+56;
      const center=beating
        ? returning ? width+28-span*((elapsed-outboundMs)/returnMs)
                    : -28+span*(elapsed/outboundMs)
        : 0;
      const points=[];
      const samples=Math.max(80,Math.min(360,Math.ceil(width/1.5)));
      for(let i=0;i<=samples;i++){
        const x=width*i/samples;
        const idle=1.45*Math.sin(x*.115-sec*1.25)
          +0.56*Math.sin(x*.26+sec*.67);
        let beat=0,suppression=0;
        if(beating){
          // Mirror the QRS sequence when the response travels back.
          const dx=returning?center-x:x-center;
          suppression=.98*gaussian(dx,24);
          beat=-1.8*gaussian(dx+24,6.3)
            +3.2*gaussian(dx+8.0,3.5)
            -14.5*gaussian(dx,2.05)
            +12.0*gaussian(dx-6.5,2.8)
            -2.6*gaussian(dx-23,7.8);
        }
        const y=Math.max(1.5,Math.min(33.5,midpoint+idle*(1-suppression)+beat));
        const point=x.toFixed(2)+' '+y.toFixed(2);
        points.push((i===0?'M':'L')+point);
      }
      path.setAttribute('d',points.join(' '));
      const bounce=returning?Math.max(0,1-(elapsed-outboundMs)/260):0;
      turn.setAttribute('opacity',bounce.toFixed(2));
    }
    function shouldAnimate(){
      return running&&displayed&&!reduced.matches&&!document.hidden;
    }
    function tick(now){
      frame=0;
      frozenAt=now;
      trace(now);
      if(shouldAnimate())frame=requestAnimationFrame(tick);
    }
    function update(){
      if(frame){cancelAnimationFrame(frame);frame=0;}
      if(!shouldAnimate()){
        // Stale, hidden and reduced-motion views never invent a pulse.
        beatAt=-Infinity;
        trace(reduced.matches?0:frozenAt);
      }else{
        frame=requestAnimationFrame(tick);
      }
    }
    function resize(){
      const measured=Math.round(svg.getBoundingClientRect().width);
      if(!measured||measured===width)return;
      width=measured;
      svg.setAttribute('viewBox',`0 0 ${width} 35`);
      turn.setAttribute('cx',String(Math.max(0,width-2)));
      trace(frozenAt);
    }
    document.addEventListener('visibilitychange',update);
    if(reduced.addEventListener)reduced.addEventListener('change',update);
    else if(reduced.addListener)reduced.addListener(update);
    if(window.ResizeObserver){
      const watcher=new ResizeObserver(resize);
      watcher.observe(svg);
    }else window.addEventListener('resize',resize);
    resize();
    trace(0);
    return {
      setActive(value){const next=!!value;if(next!==running){running=next;update();}},
      setVisible(value){const next=!!value;if(next!==displayed){displayed=next;update();}},
      active(){return shouldAnimate();},
      beat(){if(shouldAnimate()){
        beatAt=performance.now();
        // Both legs depict the LAST completed cycle, never an extra probe.
        if(!frame)frame=requestAnimationFrame(tick);
      }}
    };
  })();
  function syncWaveSignal(d, feedConnected=true){
    const live=feedConnected && d?.mode!=='inactive' && !!d?.lastEnd && !isStale(d) && hasRealChecks(d);
    const alert=feedConnected && !!d && (d.pendingTransaction||d.recoveryHold||(d.mode==='hold'&&!isStale(d)));
    const node=$('heartbeat');
    node.classList.toggle('no-signal',!live&&!alert);
    const summary=alert?'critical':live?topState(d).status:'unknown';
    node.classList.toggle('signal-degraded',summary==='degraded');
    node.classList.toggle('signal-critical',summary==='critical');
    node.classList.toggle('signal-unknown',summary==='unknown');
    waveform.setActive(live);
    node.classList.toggle('motion-active',waveform.active());
    if(!live)$('heartRing').classList.remove('pulse');
  }
  document.addEventListener('visibilitychange',()=>syncWaveSignal(state.snapshot,state.feedConnected));
  function pulseCompletedCheck(){
    // A newly completed observed cycle is the only trigger (never UI motion).
    if(!state.feedConnected||state.snapshot?.mode==='inactive'||isStale(state.snapshot)||!hasRealChecks(state.snapshot))return;
    const ring=$('heartRing');
    ring.classList.remove('pulse');
    void ring.getBoundingClientRect().width;
    ring.classList.add('pulse');
    waveform.beat();
  }
  const glyph={healthy:'✓',degraded:'!',unknown:'?',hold:'!'};
  // Classify actual shell-emitted events by action and destination pool.
  // filtered1/filtered2 are preferred-resolver subsets, not independent backups.
  // Independent backup pools are backupN/wanpoolN. Share one classifier across
  // the Overview activity feed and the full History event list.
  function eventKind(message){
    const m=String(message||'').trim();
    if (/^DNS (?:RESOLVER RESTORED|FILTERED RECOVERY):/i.test(m) ||
        /^DNS FAILBACK:.*->\s*preferred\b/i.test(m)) return 'recovery';
    if (/^(?:DNS RECOVERED:|FAST CONFIRM FAILED:)/i.test(m)) return 'info';

    // Only colour independent-backup transitions and explicitly identified
    // backup switching/recovery failures red. A filtered-pool failover is amber.
    const isPoolSwitch=/^DNS (?:FAILOVER|POOL CHANGE|SWITCH FAILED|RECOVERY FAILED|ROLLBACK FAILED|RECOVERY ATTENTION):/i.test(m);
    const targetIsIndependentBackup=/->\s*(?:backup[0-9]+|wanpool[0-9]+)\b/i.test(m);
    const failedIndependentBackup=/^DNS RECOVERY FAILED:\s*(?:backup[0-9]+|wanpool[0-9]+)\b/i.test(m);
    if (isPoolSwitch && (targetIsIndependentBackup || failedIndependentBackup)) return 'critical';

    if (/^DNS (?:RESOLVER EXCLUDED|FILTERED MEMBERSHIP|FAILOVER|POOL CHANGE|SWITCH FAILED|RECOVERY FAILED|ROLLBACK FAILED|RECOVERY ATTENTION|RECOVERY):/i.test(m)) return 'warning';
    return 'info';
  }
  // Older builds recorded this static Monitoring Only condition on every
  // scheduled check. Collapse that historical noise without deleting events,
  // and keep independent failover/recovery transitions visible.
  function distinctSwitchingModeEvents(events){
    const result=[];
    let disabledIndex=-1;
    for(const e of events){
      const message=String(e?.message||'').trim();
      if(/^AUTOMATIC SWITCHING DISABLED: Monitoring Only; no WAN change\.$/i.test(message)){
        // Keep the newest occurrence in chronological position.
        if(disabledIndex>=0)result.splice(disabledIndex,1);
        result.push(e);
        disabledIndex=result.length-1;
      }else{
        result.push(e);
        if(/^DNS (?:FAILOVER|FAILBACK|POOL CHANGE):/i.test(message))disabledIndex=-1;
      }
    }
    return result;
  }
  function renderEvent(e, recent=false){
    const kind=eventKind(e?.message);
    const symbol=kind==='recovery'?'✓':kind==='info'?'i':'!';
    const body=recent?'<div class="event-body">Recorded by ResolvGuard\'s completed scheduled check</div>':'';
    return `<div class="event event-${kind}"><div class="event-icon" aria-hidden="true">${symbol}</div><div class="event-main"><div class="event-title">${esc(e?.message)}</div>${body}</div><span class="event-time">${esc(eventTimeLabel(e,recent))}</span></div>`;
  }
  function paintOverviewSeverity(status){
    const palette={
      healthy:['var(--green)','#29564b','#1d77544d','#63e8b61d','#5cd9a41b'],
      degraded:['var(--amber)','#86633b','#95702d40','#ffbd6926','#ffbd691b'],
      critical:['var(--red)','#955355','#973e424a','#ff817e30','#ff817e1b'],
      unknown:['var(--muted)','#395058','#465e6538','#79969b1b','#79969b15']
    }[status]||['var(--muted)','#395058','#465e6538','#79969b1b','#79969b15'];
    $('heroDot').style.background=palette[0];
    $('heroDot').style.boxShadow='0 0 0 3px '+palette[3];
    $('hero').style.borderColor=palette[1];
    $('hero').style.setProperty('--rg-hero-halo',palette[2]);
    $('hero').style.setProperty('--rg-hero-ring',palette[4]);
    $('heroKicker').style.color=palette[0];
  }
  function renderOverview(){
    const d=state.snapshot,s=topState(d),r=pref(d),n=r.filter(x=>x.state==='ok').length;
    const inactive=d?.mode==='inactive',historical=inactive||!d||isStale(d);
    const recoveryAlert=!!(d?.pendingTransaction||d?.recoveryHold);
    const recursive=recursiveUnbound(d);
    $('statResolversLabel').textContent=recursive?'Preferred WAN DoT resolvers':'Preferred resolvers';
    $('preferredResolversTitle').textContent=recursive?'Preferred WAN DoT resolvers':'Preferred DNS resolvers';
    $('unboundOverviewNotice').classList.toggle('hidden',!recursive);
    $('overviewMetricsHeading').textContent=historical?'Last recorded DNS results':recursive?'External DoT checks at a glance':'Network health at a glance';
    $('resolverViewHeading').textContent=historical?'Last recorded resolver results':'Live resolver view';
    $('recentActivityDescription').textContent=recursive?'WAN DNS events · not Unbound recovery':'Actual completed failover and recovery events';
    $('resolverScopeNote').innerHTML=(historical?'<strong>Historical observations only — no current health is implied.</strong> ':'')+(recursive?'Direct authenticated DoT probes; not Unbound DNS health.':'These are <strong>direct authenticated DoT probes</strong>. Production LAN DNS still uses DNSMasq → Stubby by default.');
    syncWaveSignal(d,state.feedConnected);
    $('heroHeading').textContent=s.title; $('heroText').textContent=s.detail;
    $('heroKicker').textContent=recoveryAlert?'DNS RECOVERY ATTENTION':inactive?'MONITORING INACTIVE':(d?.mode==='hold'&&!historical)?'AUTOMATIC FAILOVER SUSPENDED':recursive
      ? s.status==='healthy'?'External DoT checks healthy':s.status==='degraded'?'External DoT checks degraded':s.status==='critical'?'External DoT checks failing':'External DoT monitoring'
      : s.status==='healthy'?'Monitoring healthy':s.status==='degraded'?'DNS degraded — operating':s.status==='critical'?'DNS CRITICAL':'Verification pending';
    paintOverviewSeverity(s.status);
    $('poolPill').textContent=(recursive?'WAN pool: ':'Active pool: ')+(d?.pool||'unknown');
    const reportedMode=recursive?'WAN failover disabled in recursive mode':(({'monitoring':'Monitoring Only','automatic':'Auto Failover configured','inactive':'Monitoring inactive','hold':'Policy safety hold'})[d?.mode]||'Unknown mode');
    $('modePill').textContent=historical&&!inactive?'Last reported: '+reportedMode+' · stale':reportedMode;
    $('heartLabel').textContent=recoveryAlert?'Recovery attention required':inactive?'Monitoring stopped · No heartbeat':(d?.mode==='hold'&&!historical)?'Protection paused · Policy hold':s.status==='healthy'?'Check complete · Healthy':s.status==='degraded'?'Check complete · Degraded':s.status==='critical'?'Critical · Attention needed':'Awaiting reliable check';
    if(recursive&&s.status!=='unknown')$('heartLabel').textContent='DoT checks · '+(s.status==='healthy'?'Healthy':s.status==='degraded'?'Degraded':'Failing');
    $('heartSub').textContent=d?.lastEnd?'Last completed '+(routerTimeLabel(d.lastEndRouter)||String(d.lastEnd).replace('T',' ').replace(/Z$/,' UTC')):'No completed cycle recorded';
    $('statResolvers').textContent=d&&r.length?`${n} / ${r.length}`:'—';
    const prefColour=historical||!hasRealChecks(d)||r.some(x=>x.state==='unknown')?'':
      n===r.length&&r.length?'green':n>0?'amber':'red';
    $('statResolvers').classList.remove('green','amber','red');
    if(prefColour)$('statResolvers').classList.add(prefColour);
    $('statResolversSub').textContent=historical?'Historical results · not current DNS health':'Preferred members passing observed policy';
    const pol=r.reduce((z,x)=>z+x.policyPass,0),fail=r.reduce((z,x)=>z+x.policyFail,0);
    $('statPolicies').textContent=d&&pol+fail?`${pol} / ${pol+fail}`:'—';
    const alternate=!!d?.pool && d.pool!=='preferred';
    $('statPoliciesLabel').textContent=alternate?'Preferred DNS probe attempts':'DNS probe results';
    $('statPoliciesDescription').textContent=historical?'Historical totals · last completed check':alternate?'Passed / total · may include repeat checks':'Passed / total attempts · latest cycle';
    $('statPool').textContent=d?.pool||'unknown';
    $('statPoolLabel').textContent=recursive?'ResolvGuard WAN pool':'Active production pool';
    $('statPoolSub').textContent=recursive?'Not used by recursive Unbound':'Read-only managed pool state';
    $('statSeq').textContent=(inactive?'Schedule OFF · ':historical?'No recent check · ':'')+(d?.lastEnd?'Completed '+(routerTimeLabel(d.lastEndRouter)||String(d.lastEnd).replace('T',' ').replace(/Z$/,' UTC')):'No completed check yet');
    $('preferredCount').textContent=r.length?(historical?`${n}/${r.length} at last check`:`${n}/${r.length} passing`):'Unenrolled / unknown';
    const activeCard=$('activePoolCard');
    activeCard.hidden=!alternate||recursive;
    if(alternate&&!recursive){
      const active=d?.activePoolVerified && Array.isArray(d.activeResolvers)?d.activeResolvers:[];
      $('activePoolTitle').textContent='Active production DNS resolvers · '+d.pool;
      $('activePoolCount').textContent=d?.activePoolVerified?active.length+' member(s)':'Unverified';
      $('activePoolDescription').textContent=d?.activePoolVerified
        ? 'Actual active WAN DNS pool membership · latest completed-cycle probe results'
        : 'Live WAN membership is not verified; no active endpoints are assumed';
      $('activeResolverList').innerHTML=active.length?active.map(x=>`<button class="resolve-row" data-resolver="${esc(x.id)}"><div class="res-left"><span class="status-glyph ${x.state==='fail'?'bad':''}">${x.state==='ok'?'✓':x.state==='fail'?'!':'?'}</span><div><div class="res-name">${esc(x.tls||x.id)}</div><div class="res-ip">${esc(x.id)} · ${esc(x.ip)}:${esc(x.port)}</div></div></div><div class="res-right"><span class="res-state ${x.state==='ok'?'green':x.state==='fail'?'red':'amber'}">${x.state==='ok'?'PASS':x.state==='fail'?'FAIL':'NOT OBSERVED'}</span><span>›</span></div></button>`).join(''):
        '<div class="empty">Active member identities could not be verified from the current WAN DNS configuration. Use SSH status to inspect the production pool.</div>';
    }
    $('resolverList').innerHTML=r.length?r.map(x=>`<button class="resolve-row" data-resolver="${esc(x.id)}"><div class="res-left"><span class="status-glyph ${x.state==='fail'?'bad':''}">${x.state==='ok'?'✓':x.state==='fail'?'!':'?'}</span><div><div class="res-name">${esc(x.tls||x.id)}</div><div class="res-ip">${esc(x.id)} · ${esc(x.ip)}:${esc(x.port)}</div></div></div><div class="res-right"><span class="res-state ${x.state==='ok'?'green':x.state==='fail'?'red':'amber'}">${x.state==='ok'?(historical?'LAST PASS':'PASS'):x.state==='fail'?(historical?'LAST FAIL':'FAIL'):'NOT OBSERVED'}</span><span>›</span></div></button>`).join(''):'<div class="empty">No preferred resolver roster available. Enroll preferred WAN DNS before monitoring.</div>';
    const ev=distinctSwitchingModeEvents(d?.events||[]).slice(-5).reverse();
    $('eventFeed').innerHTML=ev.length?ev.map(e=>renderEvent(e,true)).join(''):'<div class="empty">No switching or recovery events recorded since this router boot.</div>';
    renderHeat('overviewHeat','24');
  }
  // History bucket alignment must match the publisher's UTC half-hour/hour
  // boundaries, not the viewing browser's current minute and seconds.
  function historyWindow(period,now=Date.now()){
    const step=(period==='24'?30:60)*60000;
    const slots=period==='24'?48:168;
    return {step,slots,origin:Math.floor(now/step)*step};
  }
  // wanN is a mutable WAN-list position, never a historical resolver key.
  // Pre-fix rows lacking an endpoint are retained as *unattributed* observations.
  function historyIdentity(r){
    if(r?.legacy||r?.historyLegacy)return 'legacy:'+String(r.id||'');
    if(!r?.ip||!r?.tls||!r?.port)return '';
    return 'endpoint:'+String(r.ip).toLowerCase()+'|'+String(r.tls).toLowerCase()+'|'+String(r.port);
  }
  function historyRoster(d,period){
    const present=pref(d).map(r=>({...r})),seen=new Set(present.map(historyIdentity));
    const {step,slots,origin}=historyWindow(period),earliest=origin-(slots-1)*step;
    for(const b of state.history){
      const at=Date.parse(b.at),key=historyIdentity(b);
      if(!key||!Number.isFinite(at)||at<earliest||at>=origin+step||seen.has(key))continue;
      seen.add(key);
      if(b.legacy)present.push({id:b.id,historyLegacy:true});
      else present.push({id:b.id,ip:b.ip,tls:b.tls,port:b.port,historyArchived:true});
    }
    return present;
  }
  function renderHeat(id,period){
    const d=state.snapshot,r=historyRoster(d,period),{step,slots,origin}=historyWindow(period),minutes=step/60000;
    $(id).innerHTML=r.length?r.map(res=>{
      const bins=Array.from({length:slots},()=>({total:0,fail:0,unknown:0}));
      const resolverKey=historyIdentity(res);
      for(const b of state.history){if(historyIdentity(b)!==resolverKey)continue;
        const ts=Date.parse(b.at);if(!Number.isFinite(ts))continue;
        const age=(origin-Math.floor(ts/step)*step)/step,j=slots-1-age;
        if(j<0||j>=slots)continue;
        bins[j].total+=Number(b.samples||0);bins[j].fail+=Number(b.failures||0);bins[j].unknown+=Number(b.unknowns||0);
      }
      const passed=bins.reduce((a,b)=>a+Math.max(0,b.total-b.fail-b.unknown),0),total=bins.reduce((a,b)=>a+b.total,0);
      const current=bins[slots-1],currentCount=current.total;
      const currentMessage=currentCount?`${currentCount} resolver evaluation${currentCount===1?'':'s'} in current ${minutes}-minute segment`:`No resolver evaluations in current ${minutes}-minute segment`;
      const pending=!!state.historyPending;
      const caption=(total?Math.round(100*passed/total)+'% observed passes':'No observations')+' · '+currentMessage;
      const historicalLabel=res.historyLegacy?'Unattributed earlier history':String(res.tls||res.id);
      const historicalNote=res.historyLegacy?`${res.id} · original endpoint unknown`:
        res.historyArchived?`${res.id} · removed WAN endpoint · ${res.ip}:${res.port}`:res.id;
      return `<div class="history-row"><div class="history-name"><strong>${esc(historicalLabel)} <span style="color:#7e9ca5;font-weight:400">${esc(historicalNote)}</span></strong><span class="history-live-count ${pending?'pending':''}" data-history-count="${esc(resolverKey)}" title="${esc(caption)}">${currentCount} evaluations / ${minutes} min${pending?' · syncing…':''}</span></div><div class="compact-heat">${bins.map((b,j)=>{
        const cls=b.total?(b.fail?'fail':b.unknown?'unknown':'ok'):'unknown';
        const currentCell=j===slots-1;
        const liveClass=currentCell?' is-current'+(state.historyAdvanced?' history-new':''):'';
        const detail=b.total?`${b.total} resolver evaluations, ${b.fail} failed, ${b.unknown} unknown`:'No evaluation in interval';
        const bucketStart=new Date(origin-(slots-1-j)*step).toISOString();
        return `<button class="hcell ${cls}${liveClass}" data-bin="${j}" data-period="${period}" data-history-key="${esc(resolverKey)}" data-start="${bucketStart}" title="${esc(detail)}" aria-label="${esc(historicalLabel)}, ${esc(detail)}"></button>`;
      }).join('')}</div></div>`;
    }).join(''):'<div class="empty">No preferred resolver inventory yet.</div>';
  }
  // Preserve the normal aggregate feed for fast polling; detailed records are
  // fetched on-demand only when the user selects an interval.
  function historySignature(rows){return rows.slice(-16).map(b=>[b.at,historyIdentity(b),b.samples,b.failures,b.unknowns].join('|')).join('~');}
  function renderHistory(){
    const d=state.snapshot;
    $('unboundHistoryNotice').classList.toggle('hidden',!recursiveUnbound(d));
    $('histObservations').textContent=String(state.history.reduce((a,b)=>a+Number(b.samples||0),0));
    $('histPreferred').textContent=String(pref(d).length||'—');
    $('histAxis').innerHTML=state.period==='24'?'<span>24 hours ago</span><span>12 hours ago</span><span>Now</span>':'<span>7 days ago</span><span>3.5 days ago</span><span>Now</span>';
    renderHeat('fullHeat',state.period);
    const ev=distinctSwitchingModeEvents(d?.events||[]).reverse();
    $('historyEvents').innerHTML=ev.length?ev.map(e=>renderEvent(e)).join(''):'<div class="empty">No logged recovery/failover events since the current boot.</div>';
  }
  async function fetchHistoryDetails(){
    if(state.detailCache?.lastEnd===state.lastEnd)return state.detailCache;
    const urls=['/ext/ResolvGuard/history-records.htm','/ext/ResolvGuard/history-failures.htm'];
    const rows=await Promise.all(urls.map(async url=>{
      const response=await fetch(url+'?t='+Date.now(),{cache:'no-store',credentials:'same-origin'});
      if(!response.ok)throw Error(url+' HTTP '+response.status);
      return (await response.text()).split(/\r?\n/).filter(Boolean);
    }));
    const evaluations=[];
    for(const line of rows[0]){
      const fields=line.split('|'),[at,id,status,routerAt='',ip='',tls='',port='']=fields;
      if(!/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$/.test(at)||!/^wan[0-9]+$/.test(id)||!['ok','fail','unknown'].includes(status))continue;
      if(fields.length!==3&&fields.length!==4&&fields.length!==7)continue;
      const legacy=fields.length!==7;
      if(!legacy&&(!/^[0-9a-fA-F:.]+$/.test(ip)||!/^[A-Za-z0-9_.-]+$/.test(tls)||!/^\d+$/.test(port)))continue;
      evaluations.push({at,id,status,routerAt,ip,tls,port,legacy});
    }
    const failures=[];
    for(const line of rows[1]){
      const parts=line.split('|');
      if(parts.length!==8&&parts.length!==11)continue;
      const [cycleAt,at,routerAt,phase,id,qname,qtype,reason,ip='',tls='',port='']=parts;
      if(!/^\d{4}-/.test(cycleAt)||!/^\d{4}-/.test(at)||!/^\w[\w-]*$/.test(id)||!qname||!qtype||!reason)continue;
      const legacy=parts.length!==11;
      if(!legacy&&(!/^[0-9a-fA-F:.]+$/.test(ip)||!/^[A-Za-z0-9_.-]+$/.test(tls)||!/^\d+$/.test(port)))continue;
      failures.push({cycleAt,at,routerAt,phase,id,qname,qtype,reason,ip,tls,port,legacy});
    }
    const data={lastEnd:state.lastEnd,evaluations,failures};state.detailCache=data;return data;
  }
  // Preserve UTC for comparisons and aligned history buckets. Display times
  // in the router's timezone, never the viewing browser's timezone. New records
  // have their own exact router wall clock. Legacy rows use the latest known
  // router offset; that approximation can cross a daylight-saving transition.
  function historyRouterOffset(reference){
    const stamp=String(reference||'');
    if(!/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}[+-]\d{4}$/.test(stamp))return null;
    const m=/([+-])(\d\d)(\d\d)$/.exec(stamp);
    const hours=Number(m[2]),minutes=Number(m[3]);
    if(hours>14||minutes>59||(hours===14&&minutes))return null;
    return (m[1]==='-'?-1:1)*(hours*60+minutes);
  }
  function historyRouterReference(reference){
    return historyRouterOffset(reference)!==null?reference:state.snapshot?.lastEndRouter||'';
  }
  function historyStamp(utc,routerAt){
    const when=Date.parse(utc||'');
    if(!Number.isFinite(when))return 'Unknown time';
    if(historyRouterOffset(routerAt)!==null)return routerTimeLabel(routerAt);
    const offset=historyRouterOffset(historyRouterReference(''));
    if(offset===null)return new Date(when).toISOString().slice(0,19).replace('T',' ')+' UTC';
    return new Date(when+offset*60000).toISOString().slice(0,19).replace('T',' ');
  }
  function historyRange(start,end,reference){
    const offset=historyRouterOffset(historyRouterReference(reference));
    if(offset===null)return `${new Date(start).toISOString().slice(0,16).replace('T',' ')} – ${new Date(end).toISOString().slice(11,16)} UTC`;
    const a=new Date(start+offset*60000).toISOString(),b=new Date(end+offset*60000).toISOString();
    return `${a.slice(0,16).replace('T',' ')} – ${b.slice(0,10)===a.slice(0,10)?b.slice(11,16):b.slice(0,16).replace('T',' ')}`;
  }
  async function selectBin(key,period,startStamp){
    const start=Date.parse(startStamp),{step}=historyWindow(period),end=start+step;
    const res=historyRoster(state.snapshot,period).find(r=>historyIdentity(r)===key);
    if(!res||!Number.isFinite(start))return;
    const label=res.historyLegacy?`Unattributed earlier ${res.id}`:(res.historyArchived?`Former ${res.tls}`:res.tls);
    const selection=++state.historySelection;
    const panel=$('selectedInterval');
    panel.innerHTML=`<div class="eyebrow">Loading retained observations</div><h3>${esc(label)} · ${esc(historyRange(start,end,''))}</h3><p class="desc">Reading the router's completed-cycle history…</p>`;
    try{
      const data=await fetchHistoryDetails();if(selection!==state.historySelection)return;
      const relevant=data.evaluations.filter(x=>historyIdentity(x)===key&&Date.parse(x.at)>=start&&Date.parse(x.at)<end).sort((a,b)=>Date.parse(a.at)-Date.parse(b.at));
      const detail=data.failures.filter(x=>historyIdentity(x)===key&&Date.parse(x.cycleAt)>=start&&Date.parse(x.cycleAt)<end);
      const failed=relevant.filter(x=>x.status==='fail').length,unknown=relevant.filter(x=>x.status==='unknown').length;
      const passed=relevant.length-failed-unknown,reference=relevant.find(x=>routerTimeLabel(x.routerAt))?.routerAt||'';
      const title=historyRange(start,end,reference);
      const summary=`<div class="history-detail-summary"><div class="history-detail-stat"><strong>${relevant.length}</strong><span>Evaluations</span></div><div class="history-detail-stat"><strong>${passed}</strong><span>Passed</span></div><div class="history-detail-stat"><strong>${failed}</strong><span>Failed</span></div><div class="history-detail-stat"><strong>${unknown}</strong><span>Unknown</span></div></div>`;
      const entries=relevant.map(x=>{
        const diagnostics=detail.filter(y=>y.cycleAt===x.at);
        const hasDetails=diagnostics.length>0;
        const message=x.status==='fail'?(hasDetails?diagnostics.map(y=>`<div class="history-reason"><strong>${esc(y.qname)} · ${esc(y.qtype)}</strong> · ${esc(y.reason)}<div>${esc(historyStamp(y.at,y.routerAt))} · ${esc(y.phase)} probe</div></div>`).join(''):'Detailed policy failures were not retained for this older evaluation.')
          :x.status==='ok'?'All configured DNS policy checks for this resolver passed during this completed evaluation.':'No conclusive result was recorded for this resolver.';
        return `<details class="history-evaluation ${x.status}"><summary><span class="history-time">${esc(historyStamp(x.at,x.routerAt))}</span><span class="history-result">${x.status==='ok'?'PASS':x.status==='fail'?'FAIL':'UNKNOWN'}</span><span aria-hidden="true">⌄</span></summary><div class="history-reasons">${message}</div></details>`;
      }).join('');
      panel.innerHTML=`<div class="eyebrow">Recorded historical interval · ${esc(label)}</div><h3>${esc(title)}</h3>${summary}<div class="history-detail-heading">Individual completed-cycle results</div><div class="history-evaluations">${entries||'<div class="desc">No resolver evaluations were retained in this interval.</div>'}</div><p class="history-detail-note">Each row is a completed resolver evaluation, not an individual DNS query. Missing historical policy details cannot be reconstructed.</p>`;
    }catch(e){if(selection!==state.historySelection)return;
      panel.innerHTML=`<div class="eyebrow">Detailed history unavailable</div><h3>${esc(label)}</h3><p class="desc">Unable to read the router's per-cycle records: ${esc(e.message)}. The timeline summary is still available; install both updated source files and remount the WebUI for drill-down.</p>`;
    }
  }
  function renderPaths(){
    const d=state.feedConnected?state.snapshot:null;
    const fresh=!!d&&!isStale(d);
    const pool=String(d?.pool||'unknown');
    const verified=fresh&&d?.activePoolVerified===true;
    const active=verified&&Array.isArray(d.activeResolvers)?d.activeResolvers:[];
    const ub=fresh&&d?.unboundDetected===true;
    const pathsCurrent=fresh&&d?.dnsmasqPathsVersion===1&&d.exceptionsReadable===true;
    const defaultRoute=pathsCurrent?d.dnsmasqDisplayDefault:'unknown';
    const pathsLimited=pathsCurrent&&d.dnsmasqPathsLimited===true;
    const observedRoute=pathsLimited?d.dnsmasqObservedDefault:defaultRoute;
    const route=ub?(observedRoute==='unbound'?'dnsmasq':String(d.unboundRoute||'none')):'none';
    const viaUnbound=route==='dnsmasq'||route==='direct';
    const upstream=viaUnbound?String(d.unboundUpstream||'unknown'):'none';
    $('unboundPathNotice').classList.toggle('hidden',!(viaUnbound&&upstream==='recursive'));
    const viaStubby=!viaUnbound||upstream==='stubby';
    const direct=route==='direct';
    const ubRunning=ub&&d.unboundRunning===true;
    const ubPort=String(d?.unboundPort||'unknown');
    const stubbyVerified=fresh&&d?.strictDoTVerified===true;
    // The read-only path inventory never supplies WAN-switching authorization.
    const dnsmasqConfigured=defaultRoute==='stubby';
    const unboundDnsmasqConfigured=defaultRoute==='unbound';
    const observedStubby=pathsLimited&&observedRoute==='stubby';
    const observedUnbound=pathsLimited&&observedRoute==='unbound';
    $('pathSafetyNotice').classList.toggle('hidden',!(fresh&&upstream!=='recursive'&&
      (dnsmasqConfigured||unboundDnsmasqConfigured||observedStubby||observedUnbound)&&d.dnsmasqDefaultVerified!==true));
    const wanVerified=verified&&viaStubby;
    const checks=[];
    if(viaUnbound){
      checks.push({title:'DNSMasq route',state:direct?'Bypassed':unboundDnsmasqConfigured?'Configured':observedUnbound?'Configured · inspected':'Route detected',ok:!direct&&unboundDnsmasqConfigured,
        detail:direct?'DNSMasq DNS disabled in config':unboundDnsmasqConfigured?'Exclusive default: 127.0.0.1:53535 · LAN traffic not traced':observedUnbound?'Default: 127.0.0.1:53535 · general includes not scanned':'Server: 127.0.0.1:53535 · exclusive default not verified; LAN traffic not traced'});
      checks.push({title:'Unbound',state:ubRunning?'Running':'Not running',ok:ubRunning,
        detail:ubPort==='unknown'?'Configured listener unknown':'Configured port '+ubPort+' · live listener not tested'});
      checks.push({title:'Unbound upstream',state:upstream==='stubby'?'Stubby forwarding':upstream==='recursive'?'Recursive mode':upstream==='other'?'Other forwarder':'Unknown',ok:upstream==='stubby'||upstream==='recursive',
        detail:upstream==='stubby'?'Root forward-zone → 127.0.1.1:53':upstream==='recursive'?'No root forward-zone found':upstream==='other'?'Not the managed Stubby default':'Configuration not established'});
      if(viaStubby) checks.push({title:'Strict DoT / WAN',state:stubbyVerified&&wanVerified?'Configured':'Not verified',ok:stubbyVerified&&wanVerified,
        detail:stubbyVerified&&wanVerified?'Default path · Stubby TLS · '+active.length+' WAN member(s)':'WAN/Stubby configuration not fully verified'});
    }else{
      checks.push({title:'DNSMasq default',state:dnsmasqConfigured?'Configured':observedStubby?'Configured · inspected':'Not verified',ok:dnsmasqConfigured,detail:dnsmasqConfigured?'Exclusive default: 127.0.1.1:53 · LAN traffic not traced':observedStubby?'Default: 127.0.1.1:53 · general includes not scanned':'Default upstream not established from the configuration snapshot'});
      checks.push({title:'Stubby Strict DoT',state:stubbyVerified?'Verified':'Not verified',ok:stubbyVerified,detail:'Authenticated TLS configuration'});
      checks.push({title:'WAN pool membership',state:verified?'Verified':'Not verified',ok:verified,detail:'Live WAN rulelist matches '+pool});
      if(ub)checks.push({title:'Unbound',state:ubRunning?'Running':'Not running',ok:ubRunning,detail:'Not identified in active DNSMasq path'});
    }
    const show=id=>$(id).classList.remove('hidden');
    const hide=id=>$(id).classList.add('hidden');
    (direct?hide:show)('pathDnsmasqNode');
    (direct?hide:show)('pathDnsmasqArrow');
    (viaUnbound?show:hide)('pathUnboundNode');
    (viaUnbound?show:hide)('pathUnboundArrow');
    (viaStubby?show:hide)('pathStubbyNode');
    (viaStubby?show:hide)('pathStubbyArrow');
    const finalName=viaStubby?(pool==='unknown'?'WAN pool':pool):upstream==='recursive'?'Recursive DNS':'Upstream DNS';
    $('pathRouteTitle').textContent=viaUnbound?'LAN → '+(direct?'Unbound':'DNSMasq → Unbound')+(viaStubby?' → Stubby → DoT upstream':upstream==='recursive'?' → Recursive DNS':' → upstream DNS'):!(dnsmasqConfigured||observedStubby)?'LAN default route not verified':'LAN → DNSMasq → Stubby → DoT upstream';
    $('pathRouteDescription').textContent=viaUnbound?'Unbound configuration detected · LAN traffic not traced':(dnsmasqConfigured||observedStubby)?'Configured default forwarding · LAN traffic not traced':'Default route not established · LAN traffic not traced';
    $('pathPoolBadge').textContent=viaUnbound&&!viaStubby?'Unbound path':'Pool: '+pool;
    $('pathFeedBadge').textContent=!d?'Feed unavailable':fresh?'Current snapshot':'Stale snapshot';
    $('pathDnsmasqDetail').textContent=viaUnbound?direct?'DNSMasq DNS bypassed':unboundDnsmasqConfigured?'Exclusive default: Unbound':observedUnbound?'Default: Unbound · inspected files':'Unbound forwarding route detected; not fully verified':checks[0].ok?'Exclusive default: Stubby':observedStubby?'Default: Stubby · inspected files':'Not verified';
    $('pathUnboundDetail').textContent=ubRunning?'Process running · port '+ubPort:'Process not running';
    $('pathStubbyDetail').textContent=stubbyVerified?'Strict DoT configured':'Not verified';
    $('pathWanName').textContent=finalName;
    $('pathWanDetail').textContent=viaStubby?(verified?active.length+' WAN member(s)':'Unverified membership'):upstream==='recursive'?'No default forward-zone detected':upstream==='other'?'Not the managed WAN pool':'Upstream not verified';
    [['pathDnsmasqNode',!direct&&checks[0].ok],['pathUnboundNode',ubRunning&&viaUnbound],['pathStubbyNode',stubbyVerified&&viaStubby],['pathWanNode',wanVerified]].forEach(([id,ok])=>{
      $(id).classList.toggle('path-node-verified',!!ok);
      $(id).classList.toggle('path-node-unverified',!ok);
    });
    $('pathWanNode').classList.toggle('path-node-backup',wanVerified&&/^(backup|wanpool)[0-9]+$/.test(pool));
    $('pathWanNode').classList.toggle('path-node-filtered',wanVerified&&/^filtered[12]$/.test(pool));
    $('pathVerification').innerHTML=checks.map(c=>`<div class="path-check"><span class="path-check-label">${esc(c.title)}</span><strong class="${c.ok?'green':'amber'}">${esc(c.state)}</strong><small>${esc(c.detail)}</small></div>`).join('');
    const rows=pathsCurrent&&!direct&&Array.isArray(d.exceptions)?d.exceptions:[];
    // Group matching domains, but retain each configured endpoint and source.
    const zones=new Map();
    rows.forEach(r=>{
      const domain=String(r.domain).toLowerCase();
      if(!zones.has(domain))zones.set(domain,[]);
      zones.get(domain).push(r);
    });
    // Draw the split from the same current inventory used by the detail list.
    const branched=zones.size>0;
    $('pathFlow').classList.toggle('path-branched',branched);
    ['pathFork','pathDefaultLabel','pathScopedLane','pathScopedSummary'].forEach(id=>$(id).classList.toggle('hidden',!branched));
    $('pathSectionTitle').textContent=branched?'Production DNS path · default & scoped':'Production DNS path · default route';
    const zoneCount=zones.size+' DNS zone'+(zones.size===1?'':'s');
    const ruleCount=rows.length+' forwarding rule'+(rows.length===1?'':'s');
    $('pathScopedSummary').textContent=branched?zoneCount+' · '+ruleCount:'';
    $('pathScopedZones').textContent=branched?zoneCount:'';
    $('pathDefaultLabel').textContent=(dnsmasqConfigured||unboundDnsmasqConfigured||observedStubby||observedUnbound)?'Default DNS':'Default DNS · not verified';
    const scopedEndpoints=Array.from(new Set(rows.map(r=>String(r.upstream))));
    $('pathScopedEndpoints').innerHTML=scopedEndpoints.slice(0,6).map(endpoint=>`<code>${esc(endpoint)}</code>`).join('')+
      (scopedEndpoints.length>6?`<small>+ ${scopedEndpoints.length-6} more · see exceptions below</small>`:'');
    if(branched){
      $('pathRouteTitle').textContent='LAN → DNSMasq · default and scoped forwarding';
      $('pathRouteDescription').textContent='Configured paths · LAN traffic not traced';
    }
    $('pathExceptionTitle').textContent='DNSMasq conditional forwarding';
    $('pathExceptionSource').textContent='Primary DNSMasq configuration and explicit upstream files · read-only';
    $('pathExceptionCount').textContent=direct?'Not applicable':!pathsCurrent?'Unknown':
      rows.length+' rule'+(rows.length===1?'':'s')+' · '+zones.size+' zone'+(zones.size===1?'':'s');
    $('exceptionList').innerHTML=direct?'<div class="empty">DNSMasq DNS is disabled in the detected direct Unbound path.</div>':
      !pathsCurrent?'<div class="empty">No fresh DNSMasq upstream snapshot. An inspected source may be unreadable or unsupported; install both updated files if the feed is older.</div>':
      rows.length?Array.from(zones,([domain,rules])=>{
        const sources=new Set(rules.map(r=>r.source));
        const endpoints=rules.map(r=>`<code>${esc(r.upstream)}</code>${sources.size>1?`<div class="muted">${esc(r.source)}</div>`:''}`).join('');
        const source=sources.size===1?`<div class="muted">${esc(rules[0].source)}</div>`:'';
        return `<div class="exception"><div><div class="muted">Matching domain</div><strong>${esc(domain)}</strong></div><div><div class="muted">Configured upstreams</div>${endpoints}${source}</div><span class="warn-pill">Conditional forwarding</span></div>`;
      }).join(''):
      '<div class="empty"><strong>No domain-scoped upstream rules</strong>No alternate upstream rules found in the inspected configuration.</div>';
    const standard=pathsCurrent&&!direct?Number(d.dnsmasqStandardRules||0):0;
    $('pathExceptionNote').textContent=(pathsCurrent&&!direct?
      'Only matching domains use the listed upstreams. '+(standard?standard+' standard-upstream selection rule'+(standard===1?'':'s')+' in inspected files (server=/domain/#) '+(standard===1?'is':'are')+' not counted as alternate upstreams. ':'')+
      (pathsLimited?'General configuration includes are not scanned; other routes may exist and default exclusivity is not verified. ':''): '')+
      'Configuration evidence only; client query routing is not traced.';
  }
  function openInspector(id){const d=state.snapshot,r=(d?.activeResolvers||[]).find(x=>x.id===id)||(d?.resolvers||[]).find(x=>x.id===id);if(!r)return;
    $('inspectContent').innerHTML=`<h2>${esc(r.tls||r.id)} · ${esc(r.id)}</h2><p class="desc">Latest completed scheduled observation</p><div class="inspect-field"><span>Status</span><strong>${r.state==='ok'?'PASS':r.state==='fail'?'FAIL':'NOT OBSERVED'}</strong></div><div class="inspect-field"><span>DNS address</span><strong>${esc(r.ip)}:${esc(r.port)}</strong></div><div class="inspect-field"><span>TLS authentication</span><strong>${esc(r.tls)}</strong></div><div class="inspect-field"><span>Passed policy records</span><strong>${Number(r.policyPass||0)}</strong></div><div class="inspect-field"><span>Failed policy records</span><strong>${Number(r.policyFail||0)}</strong></div><p class="desc" style="margin-top:24px">The totals include repeated fast-confirmation probes where applicable. They are not unique DNS-policy counts.</p>`;
    $('inspectBackdrop').classList.add('open');$('inspector').classList.add('open');$('inspector').setAttribute('aria-hidden','false');$('inspectorClose').focus();
    // Embedded in Merlin's native page: bring the inspector into view when
    // a resolver card was clicked further down the router page.
    if(document.body.classList.contains('rg-embedded') && window.frameElement){
      try{window.frameElement.scrollIntoView({block:'start',behavior:'smooth'});}catch(e){}
    }
  }
  function closeInspector(){$('inspectBackdrop').classList.remove('open');$('inspector').classList.remove('open');$('inspector').setAttribute('aria-hidden','true');}
  function tab(name){closeSettingHelp();state.tab=name;waveform.setVisible(name==='overview');syncWaveSignal(state.snapshot,state.feedConnected);document.querySelectorAll('[data-tab]').forEach(el=>{const active=el.dataset.tab===name;el.classList.toggle('active',active);});document.querySelectorAll('.tab').forEach(el=>el.classList.toggle('active',el.id===name));const m={overview:['Dashboard overview','Your DNS reliability, clearly visible.'],history:['Health history','Observed DNS reliability'],paths:['DNS paths & exceptions','Inspect production routing, and scoped bypasses.'],backups:['Backup & alternate resolvers','Manage ResolvGuard backup DoT endpoints.'],checks:['DNS health checks','Add, edit and remove independent DNS answer validation rules.'],settings:['ResolvGuard settings','Configure monitoring thresholds and timing using TLS authentication.']}[name];$('pageTitle').textContent=m[0];$('pageDesc').textContent=m[1];if(name==='history')renderHistory();if(name==='paths')renderPaths();if(name==='settings'||name==='backups'||name==='checks')loadConfig();if(name==='checks'&&!dnssecState.busy)loadDNSSECResult();}
  async function load(url){const response=await fetch(url+'?t='+Date.now(),{cache:'no-store',credentials:'same-origin'});if(!response.ok)throw Error('HTTP '+response.status);const d=JSON.parse(await response.text());if(d.schema!==1)throw Error('Unsupported feed schema');return d;}
  async function refresh(){if(state.polling)return;state.polling=true;try{
      const d=await load('/ext/ResolvGuard/status.htm');
      const changed=!!d.lastEnd && d.lastEnd!==state.lastEnd;
      if(changed)state.detailCache=null;
      const first=state.snapshot===null;
      state.snapshot=d;state.lastFetch=Date.now();state.feedConnected=true;
      $('feedStatus').textContent='ROUTER FEED · '+(d.mode==='inactive'?'MONITORING OFF':isStale(d)?'STALE':'CONNECTED');
      $('feedStatus').classList.toggle('demo',d.mode!=='inactive'&&isStale(d));
      state.historyAdvanced=false;
      if(changed&&!first){
        state.historyPending=d.lastEnd;
        state.historyBaseline=historySignature(state.history);
        state.historyAttempts=0;
      }
      // Retry only while awaiting a newly published history snapshot. If the
      // first read races the publisher, do not remain one heartbeat behind.
      if(first||changed||state.historyPending){
        try{
          const h=await load('/ext/ResolvGuard/history.htm');
          const incoming=Array.isArray(h.buckets)?h.buckets:[];
          const oldSignature=historySignature(state.history);
          const newSignature=historySignature(incoming);
          state.history= incoming;
          if(!first && newSignature!==oldSignature)state.historyAdvanced=true;
          if(state.historyPending){
            state.historyAttempts++;
            if(newSignature!==state.historyBaseline || state.historyAttempts>=8){
              state.historyPending='';state.historyAttempts=0;
            }
          }
        }catch(e){
          console.warn('ResolvGuard history unavailable:',e.message);
          if(state.historyPending && ++state.historyAttempts>=8){state.historyPending='';state.historyAttempts=0;}
        }
      }
      state.lastEnd=d.lastEnd||'';
      // Keep the heartbeat tied solely to completed checks. The history can
      // refresh separately after status without inventing another beat.
      renderOverview();if(state.tab==='history')renderHistory();if(state.tab==='paths')renderPaths();if(state.tab==='settings'&&state.config)renderSettingsSummary();
      if(changed&&!first&&!isStale(d))pulseCompletedCheck();
    }catch(e){
      state.feedConnected=false;
      $('unboundOverviewNotice').classList.add('hidden');
      $('unboundHistoryNotice').classList.add('hidden');
      $('feedStatus').textContent='ROUTER FEED · UNAVAILABLE';$('feedStatus').classList.add('demo');
      syncWaveSignal(state.snapshot,false);
      paintOverviewSeverity('unknown');
      $('heroKicker').textContent='Verification pending';
      $('heartLabel').textContent='Feed unavailable';
      $('statResolvers').textContent='—';
      $('statResolvers').classList.remove('green','amber','red');
      $('heroHeading').textContent='Cannot load ResolvGuard data.';
      $('heroText').textContent='The WebUI data feed is unavailable. No health state is assumed. Confirm the WebUI publisher is installed and a scheduled check has completed.';
      console.warn('ResolvGuard feed:',e.message);
      if(state.tab==='paths')renderPaths();
    }finally{state.polling=false;}
  }
  document.addEventListener('click',e=>{
    const t=e.target.closest('[data-tab]');if(t){tab(t.dataset.tab);return;}
    const b=e.target.closest('[data-bin]');if(b){tab('history');selectBin(b.dataset.historyKey,b.dataset.period,b.dataset.start);$('selectedInterval').scrollIntoView({behavior:'smooth',block:'center'});return;}
    const r=e.target.closest('[data-resolver]');if(r)openInspector(r.dataset.resolver);
  });
  // A real manual health check uses the native ASUS authentication/session and
  // service-event hook. The result feed is separate from scheduled monitoring.
  const manualUrl='/ext/ResolvGuard/manual.htm';
  async function manualFeed(){
    try{return await load(manualUrl);}catch(e){return null;}
  }
  function manualStatus(title,message,html){
    $('manualPanel').hidden=false;
    $('manualTitle').textContent=title;
    $('manualSummary').textContent=message;
    $('manualResults').innerHTML=html||'';
  }
  function manualFinish(){
    state.manualBusy=false;
    $('runHealthCheck').disabled=false;
    $('runHealthCheck').textContent='Run Health Check';
    if(state.manualPolling!==null){clearInterval(state.manualPolling);state.manualPolling=null;}
  }
  function renderManual(data){
    if(data.status==='running'){
      manualStatus('Health check running','Authenticated DoT queries are being evaluated against the current policy.',
        '<span class="manual-inline-busy"></span>Probing configured DNS resolvers…');
      return;
    }
    if(data.status==='error'){
      manualStatus('Health check could not complete',data.message||'A router-side error interrupted the manual evaluation.',
        '<p class="manual-status amber">Not completed</p>');
      manualFinish();return;
    }
    if(data.status!=='complete')return;
    const passed=Number(data.passed||0),failed=Number(data.failed||0);
    const rs=Array.isArray(data.resolvers)?data.resolvers:[];
    const checks=Array.isArray(data.checks)?data.checks:[];
    const allPass=failed===0&&passed>0;
    let html=`<p class="manual-status ${allPass?'green':'amber'}">${allPass?'All policy checks passed':failed+' policy check(s) failed'}</p>`;
    html+=`<p class="desc">${passed} passed · ${failed} failed · Completed ${esc(new Date(Number(data.completedEpoch)*1000).toLocaleString())}</p>`;
    html+='<div class="manual-grid">'+rs.map(r=>`<div class="manual-item"><strong>${esc(r.id)} — <span class="${Number(r.failed)?'amber':'green'}">${Number(r.failed)?'FAILED':'PASS'}</span></strong><small>${esc(r.ip)}:${esc(r.port)} · ${esc(r.tls)}</small><small>${Number(r.passed)||0} passed · ${Number(r.failed)||0} failed</small></div>`).join('')+'</div>';
    html+='<div class="manual-log">'+rs.map(r=>`<details><summary>${esc(r.id)} — ${Number(r.passed)||0} passed / ${Number(r.failed)||0} failed</summary>${checks.filter(c=>c.id===r.id).map(c=>`<div class="manual-check"><span class="${c.result==='PASS'?'pass':'fail'}">${esc(c.result)}</span> ${esc(c.hostname)} ${esc(c.type)}<div class="desc">${esc(c.detail||'')}</div></div>`).join('')}</details>`).join('')+'</div>';
    manualStatus('Manual health check complete','Results of independently authenticated DNS-over-TLS queries.',html);
    manualFinish();
  }
  async function pollManual(){
    if(!state.manualBusy)return;
    if(Date.now()-state.manualRequestedAt>300000){
      manualStatus('Health check timeout','The router did not publish a completed result within five minutes. Inspect the router log.',
        '<p class="manual-status amber">Timed out</p>');
      manualFinish();return;
    }
    const d=await manualFeed();
    if(!state.manualBusy)return;
    if(d && d.requestId && d.requestId!==state.manualPreviousId){
      state.manualRunId=d.requestId;
      renderManual(d);
      return;
    }
    if(Date.now()-state.manualRequestedAt>15000 && !state.manualRunId){
      manualStatus('Health check was not started','No new router-side request appeared. Verify the service-event hook and browser authentication.',
        '<p class="manual-status amber">Request not received</p>');
      manualFinish();
    }
  }
  async function runManualHealthCheck(){
    if(state.manualBusy)return;
    state.manualBusy=true;state.manualRunId='';
    $('runHealthCheck').disabled=true;
    $('runHealthCheck').textContent='Checking…';
    manualStatus('Starting manual health check','This checks the configured policy through independent authenticated DoT probes.',
      '<span class="manual-inline-busy"></span>Sending request to the router…');
    const old=await manualFeed();
    state.manualPreviousId=old?.requestId||'';
    state.manualRequestedAt=Date.now();
    try{
      if(window.parent===window || typeof window.parent.rgRequestManualCheck!=='function' || !window.parent.rgRequestManualCheck())
        throw Error('Open the dashboard through WAN → ResolvGuard to use the authenticated ASUS service action.');
    }catch(e){
      manualStatus('Cannot run health check',e.message,'<p class="manual-status amber">Not started</p>');
      manualFinish();return;
    }
    state.manualPolling=setInterval(pollManual,1500);
    pollManual();
  }
  // DNSSEC has its own authenticated service-event and volatile result feed.
  // Viewing the tab or polling this feed NEVER starts a router-side probe.
  const dnssecUrl='/ext/ResolvGuard/dnssec.htm';
  const dnssecLabels={signed:'Signed domain · NOERROR + AD + A',rejected:'Broken signature · SERVFAIL',bypass:'Checking disabled · NOERROR + CD + A'};
  async function dnssecFeed(){try{
    const d=await load(dnssecUrl);
    return d.kind==='dnssec'?d:null;
  }catch(e){return null;}}
  function finishDNSSEC(){
    dnssecState.busy=false;
    $('runDNSSEC').disabled=false;
    $('runDNSSEC').textContent='Run DNSSEC Diagnostics';
    if(dnssecState.polling!==null){clearInterval(dnssecState.polling);dnssecState.polling=null;}
  }
  function renderDNSSEC(d){
    const rs=Array.isArray(d.resolvers)?d.resolvers:[];
    const checks=Array.isArray(d.checks)?d.checks:[];
    if(d.status==='running'){
      $('dnssecSummary').textContent='DNSSEC diagnostics running against the configured authenticated DoT endpoints…';
      $('dnssecResults').innerHTML='<span class="manual-inline-busy"></span>Checking signed and deliberately invalid DNSSEC responses…';
      return;
    }
    if(d.status==='error'){
      $('dnssecSummary').textContent='DNSSEC diagnostics could not complete: '+(d.message||'Router-side error');
      $('dnssecResults').innerHTML='<p class="manual-status amber">Not completed; automatic failover is unaffected.</p>';
      finishDNSSEC();return;
    }
    if(d.status!=='complete')return;
    const pass=Number(d.passed||0),fail=Number(d.failed||0),inconclusive=Number(d.inconclusive||0);
    const valid=rs.length>0&&checks.length===rs.length*3&&pass+fail+inconclusive===checks.length;
    const when=Number(d.completedEpoch)>0?new Date(Number(d.completedEpoch)*1000).toLocaleString():'Unknown';
    $('dnssecSummary').textContent=(valid?`${pass} PASS · ${fail} FAIL · ${inconclusive} INCONCLUSIVE`:'Incomplete result feed')+' · Last run: '+when+' · Read only';
    if(!valid){$('dnssecResults').innerHTML='<p class="manual-status amber">Results are incomplete; no DNSSEC health is assumed.</p>';finishDNSSEC();return;}
    const allPass=fail===0&&inconclusive===0;
    let html=`<p class="manual-status ${allPass?'green':'amber'}">${allPass?'All DNSSEC diagnostic probes passed':'Some DNSSEC probes failed or were inconclusive'}</p>`;
    html+='<div class="manual-grid">'+rs.map(r=>{
      const probes=checks.filter(c=>c.id===r.id);
      const ok=probes.length===3&&probes.every(c=>c.result==='PASS');
      const statuses=probes.map(c=>c.result);
      const stateLabel=ok?'PASS':statuses.includes('FAIL')?'FAIL':'INCONCLUSIVE';
      const stateClass=ok?'green':'amber';
      return `<div class="manual-item"><strong>${esc(r.id)} — <span class="${stateClass}">${stateLabel}</span></strong><small>${esc(r.ip)}:${esc(r.port)} · TLS ${esc(r.tls)}</small>${['signed','rejected','bypass'].map(test=>{
        const result=probes.find(c=>c.test===test);
        const status=result?.result||'MISSING';
        const detail=result?.observed||'UNKNOWN';
        return `<small><span class="${status==='PASS'?'green':'amber'}">${esc(status)}</span> · ${esc(dnssecLabels[test])} · ${esc(detail)}</small>`;
      }).join('')}</div>`;
    }).join('')+'</div>';
    $('dnssecResults').innerHTML=html;
    finishDNSSEC();
  }
  async function loadDNSSECResult(){
    if(dnssecState.busy)return;
    const d=await dnssecFeed();
    if(d){dnssecState.loaded=true;renderDNSSEC(d);}
    else if(!dnssecState.loaded){$('dnssecSummary').textContent='Not run on this router since boot. Select Run DNSSEC Diagnostics to start.';}
  }
  async function pollDNSSEC(){
    if(!dnssecState.busy)return;
    if(Date.now()-dnssecState.requestedAt>480000){
      $('dnssecSummary').textContent='DNSSEC diagnostic response timeout (eight minutes). Check the router log before retrying.';
      finishDNSSEC();return;
    }
    const d=await dnssecFeed();
    if(!dnssecState.busy)return;
    if(d&&d.requestId&&d.requestId!==dnssecState.previousId){
      dnssecState.runId=d.requestId;
      renderDNSSEC(d);
      return;
    }
    if(Date.now()-dnssecState.requestedAt>20000&&!dnssecState.runId){
      $('dnssecSummary').textContent='No new DNSSEC diagnostic was started. Verify the authenticated ASUS service-event hook and WebUI mount.';
      finishDNSSEC();
    }
  }
  async function runDNSSECDiagnostics(){
    if(dnssecState.busy)return;
    dnssecState.busy=true;dnssecState.runId='';
    $('runDNSSEC').disabled=true;
    $('runDNSSEC').textContent='Checking…';
    $('dnssecSummary').textContent='Submitting read-only DNSSEC diagnostics…';
    $('dnssecResults').innerHTML='<span class="manual-inline-busy"></span>Starting router-side authenticated DoT queries…';
    const old=await dnssecFeed();
    dnssecState.previousId=old?.requestId||'';
    dnssecState.requestedAt=Date.now();
    try{
      if(window.parent===window||typeof window.parent.rgRequestDNSSECDiagnostics!=='function'||!window.parent.rgRequestDNSSECDiagnostics())
        throw Error('Open this dashboard through WAN → ResolvGuard to use the authenticated ASUS service action.');
    }catch(e){
      $('dnssecSummary').textContent='Cannot start DNSSEC diagnostics: '+e.message;
      $('dnssecResults').innerHTML='';finishDNSSEC();return;
    }
    dnssecState.polling=setInterval(pollDNSSEC,1500);
    pollDNSSEC();
  }
  // The authenticated parent page submits configuration requests through
  // Merlin's standard start_apply.htm action and owned service-event hook.
  const settingsDefs={
    SCHEDULE_INTERVAL_MINUTES:['Schedule interval (minutes)',[1,2,5,10,15,20,30,60]],
    FAST_CONFIRM_SECONDS:['Fast failure confirmation (seconds)',[0,15]],
    FAIL_THRESHOLD:['Failure threshold',[1,20]],
    RECOVERY_THRESHOLD:['Recovery threshold',[1,20]],
    TIMEOUT_SECONDS:['DoT query timeout (seconds)',[1,15]],
    BOOT_MIN_UPTIME_SECONDS:['Startup warmup (seconds)',[0,3600]],
    SYSLOG_HEALTH_INTERVAL_MINUTES:['Healthy syslog interval (minutes)',[0,15,30,60]]
  };
  // Settings help is informational only. It never calls configuration actions,
  // probes DNS, or changes the policy approval. Keep descriptions aligned with
  // the shell's actual monitoring/switching semantics.
  const settingHelp={
    SCHEDULE_INTERVAL_MINUTES:[
      'How often recurring DNS health checks run while monitoring is enabled.',
      'A shorter interval detects problems sooner but performs more DNS probes. The cron schedule is updated when the setting is applied.',
      'Changing this value does not enable monitoring or authorize automatic switching.'
    ],
    FAST_CONFIRM_SECONDS:[
      'How long to wait before rechecking an observed failure during a scheduled cycle.',
      'With a value above zero, ResolvGuard makes an extra observation after the delay. Zero disables the delayed recheck; resolver exclusion still requires two independent observations.',
      'Fast confirmation above zero requires a failure threshold of at least 2.'
    ],
    FAIL_THRESHOLD:[
      'The number of failed evaluations needed before considering automatic failover.',
      'A larger number is more conservative. A fast confirmation can supply another failed evaluation in the same scheduled cycle.',
      'Switching still requires verified resolver failures, a healthy alternative, and valid authorization.'
    ],
    RECOVERY_THRESHOLD:[
      'How many successful preferred-pool evaluations are needed before automatic recovery.',
      'When an alternate pool is active, ResolvGuard also tests the preferred pool. A larger value delays switching back to preferred.',
      'A successful check alone does not override a policy safety hold or authorize switching.'
    ],
    TIMEOUT_SECONDS:[
      'Maximum wait for each DNS query issued by ResolvGuard health checks.',
      'A longer timeout tolerates slow responses but can make checks take longer. A shorter timeout may classify slow resolvers as failed.',
      'This does not change the timeout of normal LAN client DNS requests.'
    ],
    BOOT_MIN_UPTIME_SECONDS:[
      'Minimum router uptime before scheduled DNS checks are allowed after boot.',
      'During warmup, scheduled checks skip; ResolvGuard also requires a ready clock/NTP and connected WAN.',
      'Zero skips only the minimum-uptime delay, not the NTP/WAN readiness checks.'
    ],
    SYSLOG_HEALTH_INTERVAL_MINUTES:[
      'How often to log a healthy preferred-pool heartbeat to the router syslog.',
      'Choose 15, 30, or 60 minutes to periodically log healthy results; 0 disables these extra healthy syslog messages.',
      'This is separate from WebUI heartbeat animations and does not change the monitoring schedule.'
    ]
  };
  let activeHelpTrigger=null,helpPinned=false;
  const helpBubble=$('rgSettingTooltip');
  function closeSettingHelp(){
    if(activeHelpTrigger)activeHelpTrigger.setAttribute('aria-expanded','false');
    activeHelpTrigger=null;helpPinned=false;helpBubble.hidden=true;
  }
  function positionSettingHelp(){
    if(!activeHelpTrigger||helpBubble.hidden)return;
    const b=activeHelpTrigger.getBoundingClientRect(),margin=12;
    // Keep the entire tooltip inside the embedded WebUI viewport.
    const width=helpBubble.getBoundingClientRect().width;
    const height=helpBubble.getBoundingClientRect().height;
    const left=Math.max(margin,Math.min(window.innerWidth-margin-width,b.left+b.width/2-width/2));
    const below=b.bottom+9,above=b.top-height-9;
    const top=below+height>window.innerHeight-margin&&above>=margin?above:
      Math.max(margin,Math.min(window.innerHeight-margin-height,below));
    helpBubble.style.left=left+'px';helpBubble.style.top=top+'px';
  }
  function showSettingHelp(group,pin){
    const trigger=group&&group.querySelector('.rg-help-trigger');
    if(!trigger)return;
    const help=settingHelp[trigger.dataset.help];if(!help)return;
    if(activeHelpTrigger&&activeHelpTrigger!==trigger)activeHelpTrigger.setAttribute('aria-expanded','false');
    activeHelpTrigger=trigger;helpPinned=!!pin;
    $('rgTipTitle').textContent=settingsDefs[trigger.dataset.help][0];
    $('rgTipSummary').textContent=help[0];
    $('rgTipEffect').textContent=help[1];
    $('rgTipCaution').textContent=help[2];
    helpBubble.hidden=false;trigger.setAttribute('aria-expanded','true');
    positionSettingHelp();
  }
  document.addEventListener('mouseover',e=>{
    const group=e.target.closest('.rg-setting-label-group');
    if(group&&!group.contains(e.relatedTarget)&&!helpPinned)showSettingHelp(group,false);
  });
  document.addEventListener('mouseout',e=>{
    const group=e.target.closest('.rg-setting-label-group');
    if(group&&!group.contains(e.relatedTarget)&&!helpPinned)closeSettingHelp();
  });
  document.addEventListener('focusin',e=>{
    if(e.target.matches('.rg-help-trigger')&&!helpPinned)showSettingHelp(e.target.closest('.rg-setting-label-group'),false);
  });
  document.addEventListener('focusout',e=>{
    if(e.target.matches('.rg-help-trigger')&&!helpPinned)closeSettingHelp();
  });
  document.addEventListener('click',e=>{
    const trigger=e.target.closest('.rg-help-trigger');
    if(trigger){
      e.preventDefault();e.stopPropagation();
      if(trigger===activeHelpTrigger&&helpPinned)closeSettingHelp();
      else showSettingHelp(trigger.closest('.rg-setting-label-group'),true);
    }else if(helpPinned)closeSettingHelp();
  });
  document.addEventListener('keydown',e=>{if(e.key==='Escape')closeSettingHelp();});
  window.addEventListener('resize',positionSettingHelp);
  document.addEventListener('scroll',positionSettingHelp,true);
  function configNotice(msg,isError=false){const e=$('configFeedback');e.hidden=false;e.textContent=msg;e.classList.toggle('error',isError);}
  // Loading a read-only snapshot must not mark the UI as performing a write.
  // Otherwise the first load leaves every configuration button disabled.
  function syncConfigControls(){
    const disabled=state.configBusy||state.configLoading||!state.config||!state.configFresh;
    document.querySelectorAll('#backups button,#settingsRows .rg-save-setting').forEach(e=>e.disabled=disabled);
    $('scriptCheck').disabled=disabled;
    $('scriptInstall').disabled=disabled||state.updateBusy||!state.updateAvailable;
    $('rgPolicyReview').disabled=disabled||!state.config?.policy?.reviewable;
    $('rgPolicyApprove').disabled=disabled||!state.policyReviewFingerprint||!$('rgPolicyConsent').checked;
    document.querySelectorAll('#checks .rg-check-edit,#checks .rg-check-delete,#checkSave').forEach(e=>e.disabled=disabled);
    $('rgMonitoringToggle').disabled=disabled;
    $('rgFailoverToggle').disabled=disabled||(!state.config?.policy?.automaticMarker&&
      (state.config?.policy?.recursiveUnbound||state.config?.policy?.approval!=='VALID'));
  }
  function controlsBusy(b){state.configBusy=Boolean(b);syncConfigControls();}
  function renderSettingsSummary(){
    const cfg=state.config;if(!cfg)return;
    const recursive=recursiveUnbound(state.snapshot);
    // Current router status supersedes a cached configuration snapshot.
    const liveMode=state.feedConnected?state.snapshot?.mode:null;
    const hold=liveMode==='hold'||(!liveMode&&cfg.policySafetyHold===true);
    const automatic=liveMode==='automatic'||(!liveMode&&cfg.autoFailoverEnabled===true);
    const summary=cfg.monitoringEnabled?'Monitoring enabled'+(recursive?' · WAN failover disabled in recursive mode':hold?' · POLICY SAFETY HOLD — automatic failover suspended':automatic?' · Automatic failover authorized':' · Monitoring only'):'Monitoring disabled';
    $('settingsSummary').textContent=summary+(cfg.generatedEpoch?' · Router snapshot: '+new Date(Number(cfg.generatedEpoch)*1000).toLocaleString():'');
  }
  function closePolicyReview(){
    state.policyReviewFingerprint='';
    $('rgPolicyConsent').checked=false;
    $('rgPolicyPanel').hidden=true;
    $('rgPolicyFeedback').textContent='';
    syncConfigControls();
  }
  function renderPolicySummary(){
    const p=state.config?.policy||{}, status=String(p.approval||'BLOCKED');
    $('rgPolicyState').textContent=status;
    $('rgPolicyState').className=status==='VALID'?'green':(status==='CHANGED'||status==='INVALID'||status==='BLOCKED'?'amber':'');
    const detail=p.recursiveUnbound?'Recursive Unbound detected: WAN DoT switching approval is unavailable. Monitoring Only remains supported.':
      !p.reviewable?'Approval requires enrolled preferred WAN DoT, an active preferred pool and no unresolved recovery transaction.':
      status==='VALID'?'The saved authorization matches the current DNS policy.':'Review the current policy to authorize unattended WAN DNS switching.';
    $('rgPolicyMessage').textContent=detail;
  }
  function openPolicyReview(){
    const cfg=state.config,p=cfg?.policy;
    if(state.configBusy||!state.configFresh||!p?.reviewable||!(/^[0-9a-f]{64}$/.test(p.fingerprint||'')))return;
    const items=(id,arr)=>{$(id).innerHTML=arr.length?arr.map(x=>'<li>'+esc(x)+'</li>').join(''):'<li>None configured</li>';};
    const preferred=Array.isArray(p.preferred)?p.preferred:[];
    const backups=Array.isArray(cfg.backups)?cfg.backups:[];
    const checks=Array.isArray(p.checks)?p.checks:[];
    items('rgPolicyPreferred',preferred.map(x=>x.id+' · '+x.ip+':'+x.port+' · '+x.tls));
    items('rgPolicyAlternates',backups.map(x=>x.id+' · '+x.ip+':'+x.port+' · '+x.tls));
    // WAN-derived alternate groups are also considered by the router's
    // approval validator, so do not misrepresent this list as exhaustive.
    $('rgPolicyAlternates').insertAdjacentHTML('beforeend','<li>WAN-derived provider groups: router validates eligibility during approval</li>');
    items('rgPolicyChecks',checks.map(x=>x.name+' · '+x.type+' · '+x.rcode+' · minimum '+x.minAnswers+' answers'+(x.expected?' · expected '+x.expected:'')));
    items('rgPolicyThresholds',['Failure threshold: '+cfg.settings.FAIL_THRESHOLD,'Recovery threshold: '+cfg.settings.RECOVERY_THRESHOLD,
      'Schedule interval: '+cfg.settings.SCHEDULE_INTERVAL_MINUTES+' minutes','Fast confirmation: '+cfg.settings.FAST_CONFIRM_SECONDS+' seconds',
      'Probe timeout: '+cfg.settings.TIMEOUT_SECONDS+' seconds','Startup warmup: '+cfg.settings.BOOT_MIN_UPTIME_SECONDS+' seconds']);
    $('rgPolicySafetyNotice').textContent=p.automaticMarker?
      'CAUTION: An automatic-failover marker already exists. Approving this policy can immediately restore unattended switching after the router verifies its safety conditions.':
      'Approval alone will NOT enable automatic failover. Enable it separately when ready; monitoring is a separate control.';
    $('rgPolicySafetyNotice').className=p.automaticMarker?'rg-policy-line rg-policy-alert':'rg-policy-line';
    $('rgPolicyRaw').textContent='WAN DoT list: '+(p.preferredRulelist||'Unavailable')+'\nStubby config: '+(p.stubbyConfig||'Unknown')+'\nTrusted CA file: '+(p.caFile||'Unknown');
    $('rgPolicyFingerprint').textContent='Policy fingerprint (SHA-256): '+p.fingerprint;
    state.policyReviewFingerprint=p.fingerprint;
    $('rgPolicyPanel').hidden=false;
    $('rgPolicyConsent').checked=false;
    $('rgPolicyFeedback').textContent='';
    syncConfigControls();
  }
  async function submitPolicyApproval(){
    const reviewed=state.policyReviewFingerprint;
    if(!reviewed||!$('rgPolicyConsent').checked||state.configBusy||!state.configFresh||
       state.config?.policy?.fingerprint!==reviewed)return;
    // The checksum is not an authorization on its own: the firmware service
    // action checks approval prerequisites, policy identity and safety locks.
    const reenable=state.config.policy.automaticMarker;
    if(!confirm(reenable?
      'Approve the reviewed DNS policy? An existing failover authorization marker may cause automatic WAN switching to resume immediately.':
      'Approve this DNS policy? This authorizes future automatic WAN switching, but does not enable failover by itself.'))return;
    closePolicyReview();
    await applyConfig(['policy-approve',reviewed]);
  }
  function renderMonitoringProtection(){
    const cfg=state.config;if(!cfg)return;
    const monitor=cfg.monitoringEnabled===true, marker=cfg.policy?.automaticMarker===true;
    const recursive=cfg.policy?.recursiveUnbound===true;
    const hold=marker&&cfg.policy?.approval!=='VALID';
    const mt=$('rgMonitoringToggle'),at=$('rgFailoverToggle');
    mt.setAttribute('aria-checked',monitor?'true':'false');mt.textContent=monitor?'ON':'OFF';
    at.setAttribute('aria-checked',marker?'true':'false');at.textContent=hold?'HOLD':marker?'ON':'OFF';
    $('rgFailoverExplanation').textContent=recursive?'Recursive Unbound is active: WAN DoT failover is unavailable. Monitoring Only remains supported.':
      hold?'Policy Safety Hold: automatic switching is blocked. Disable the old authorization or review and approve the changed policy.':
      'Allow approved WAN DNS recovery only after the policy and DNS path pass safety checks.';
    $('rgProtectionNotice').textContent=recursive?'Automatic failover cannot be enabled for recursive Unbound.':
      !monitor?'Monitoring is disabled; enabling automatic failover will also enable monitoring.':
      cfg.policy?.approval!=='VALID'?'Policy approval is required before enabling automatic failover.':
      'The router rechecks the active preferred pool, forwarding path, and recovery state before enabling failover.';
  }
  // Keep the allowed health-policy RR set consistent with the shell validator.
  const supportedCheckTypes=new Set(["A", "AAAA", "AFSDB", "APL", "CAA", "CDNSKEY", "CDS", "CERT", "CNAME", "CSYNC", "DHCID", "DNAME", "DNSKEY", "DS", "HINFO", "HIP", "HTTPS", "IPSECKEY", "KX", "LOC", "MX", "NAPTR", "NS", "NSEC", "NSEC3", "NSEC3PARAM", "OPENPGPKEY", "PTR", "RP", "RRSIG", "SMIMEA", "SOA", "SPF", "SRV", "SSHFP", "SVCB", "TLSA", "TXT", "URI", "ZONEMD"]);
  function resetCheck(){
    state.editingCheckKey='';
    $('checkHost').readOnly=false;$('checkType').disabled=false;
    $('checkHost').value='';$('checkType').value='A';$('checkRcode').value='NOERROR';
    $('checkCountMode').value='AT_LEAST_1';$('checkExactField').hidden=true;$('checkExact').value='1';
    $('checkExpected').value='-';$('checkEditorTitle').textContent='Add a DNS health check';
    $('checkEditorMode').textContent='Add new rule';$('checkSave').textContent='Save health check';
  }
  function renderChecks(){
    const checks=Array.isArray(state.config?.policy?.checks)?state.config.policy.checks:[];
    $('checkRulesCount').textContent=checks.length+' configured';
    $('checkRows').innerHTML=checks.length?checks.map(x=>`<div class="rg-check-row"><div class="rg-check-info"><strong>${esc(x.name)} · ${esc(x.type)}</strong><small>Response: ${esc(x.rcode)} · Answers: ${esc(x.minAnswers)} · Expected data: ${esc(x.expected||'-')}${!supportedCheckTypes.has(x.type)?' · Unsupported type: use Repair to select a valid record type':''}</small></div><div class="rg-actions"><button type="button" class="btn rg-check-edit" data-host="${esc(x.name)}" data-type="${esc(x.type)}">${supportedCheckTypes.has(x.type)?'Edit':'Repair'}</button><button type="button" class="btn rg-check-delete" data-host="${esc(x.name)}" data-type="${esc(x.type)}">Remove</button></div></div>`).join(''):
      '<div class="empty">No DNS health checks configured. Add at least one valid rule before enabling monitoring.</div>';
    syncConfigControls();
  }
  async function submitToggle(which){
    if(state.configBusy||!state.configFresh||!state.config)return;
    const cfg=state.config,monitor=cfg.monitoringEnabled===true,auto=cfg.policy?.automaticMarker===true;
    if(which==='monitor'){
      if(monitor){if(!confirm('Disable recurring DNS monitoring? This also disables automatic failover, but does not change WAN DNS.'))return;await applyConfig(['monitor-off']);}
      else{if(!confirm('Enable recurring DNS monitoring? The router will verify readiness and register scheduled checks.'))return;await applyConfig(['monitor-on']);}
    }else{
      if(auto){if(!confirm('Disable automatic DNS failover while keeping monitoring enabled? Current WAN DNS will not be restored automatically.'))return;await applyConfig(['auto-off']);}
      else{
        if(cfg.policy?.recursiveUnbound||cfg.policy?.approval!=='VALID'){configNotice('Automatic failover requires a supported DNS path and a valid approved policy.',true);return;}
        if(!confirm('Enable automatic WAN DNS switching? ResolvGuard will verify policy, preferred pool, forwarding and recovery state before allowing changes.'))return;
        await applyConfig(['auto-on']);
      }
    }
  }
  function saveCheck(){
    if(state.configBusy||!state.configFresh)return;
    const name=$('checkHost').value.trim(),type=$('checkType').value.trim(),rcode=$('checkRcode').value.trim(),
      mode=$('checkCountMode').value, count=mode==='EXACT'?$('checkExact').value.trim():mode, expected=$('checkExpected').value.trim();
    if(!/^[A-Za-z0-9_.-]{1,253}$/.test(name)||!supportedCheckTypes.has(type)||
       !/^[A-Z][A-Z0-9_]{0,31}$/.test(rcode)||
       !(count==='ANY'||count==='AT_LEAST_1'||/^[0-9]{1,4}$/.test(count))||
       !/^[A-Za-z0-9_.:@/+?%=-]{1,200}$/.test(expected)){
      configNotice('Enter a valid hostname, record type, response code, count and expected record data.',true);return;
    }
    const edit=state.editingCheckKey;
    if(edit){if(!confirm('Update this DNS health-check rule? Existing policy approval may become invalid.'))return;
      applyConfig(['check-edit',edit,name,type,rcode,count,expected]);}
    else applyConfig(['check-add',name,type,rcode,count,expected]);
  }
  function renderSettings(){
    const cfg=state.config;if(!cfg)return;
    renderPolicySummary();
    const script=cfg.script||{};
    $('scriptInstalled').textContent=script.version?'v'+script.version+(script.channel==='development'?'_'+script.build:''):'Unavailable';
    $('scriptChannel').textContent=script.channel||'Unknown';
    renderSettingsSummary();
    renderMonitoringProtection();
    closePolicyReview(); // A refreshed policy snapshot invalidates an open review.
    closeSettingHelp(); // A refreshed snapshot replaces the setting buttons.
    $('settingsRows').innerHTML=Object.entries(settingsDefs).map(([key,[title,options]])=>{
      const val=Number(cfg.settings?.[key]||0),list=options.length>2||['SCHEDULE_INTERVAL_MINUTES','SYSLOG_HEALTH_INTERVAL_MINUTES'].includes(key);
      const input=list?`<select class="rg-input" id="s_${key}">${options.map(n=>`<option value="${n}"${n===val?' selected':''}>${n}</option>`).join('')}</select>`:
        `<input class="rg-input" type="number" id="s_${key}" min="${options[0]}" max="${options[1]}" step="1" value="${val}">`;
      return `<div class="rg-setting-row"><div class="rg-setting-label-group"><label for="s_${key}">${esc(title)}</label><button type="button" class="rg-help-trigger" data-help="${key}" aria-label="Explain ${esc(title)}" aria-controls="rgSettingTooltip" aria-expanded="false" aria-describedby="rgSettingTooltip">?</button></div><div class="rg-control">${input}<button type="button" class="btn rg-save-setting" data-setting="${key}"${state.configBusy?' disabled':''}>Apply</button></div></div>`;
    }).join('');
  }
  function resetBackup(){state.editingBackupId='';$('backupId').disabled=false;for(const id of ['backupId','backupIp','backupTls'])$(id).value='';$('backupPort').value='853';$('backupMode').textContent='Add new resolver';$('backupSave').textContent='Save resolver';}
  function renderBackups(){
    const cfg=state.config;if(!cfg)return;
    const rs=Array.isArray(cfg.backups)?cfg.backups:[];
    $('backupCount').textContent=rs.length+' configured';
    $('backupPoolState').textContent='Active pool: '+(state.snapshot?.pool||'unknown');
    const groups=new Map();for(const r of rs){const key=r.tls+':'+r.port;if(!groups.has(key))groups.set(key,[]);groups.get(key).push(r.id);}
    $('backupGroups').innerHTML='<div class="card-title">Candidate alternate groups</div><p class="desc">Grouped by identical TLS hostname and port.</p>'+
      (groups.size?[...groups].map(([key,ids])=>`<div class="rg-backup-info" style="padding:8px 0"><strong>${esc(key)}</strong><small>${esc(ids.join(', '))}</small></div>`).join(''):'<p class="desc">No alternate resolver groups configured.</p>');
    $('backupRows').innerHTML=rs.length?rs.map(r=>`<div class="rg-backup-row"><div class="rg-backup-info"><strong>${esc(r.id)} · ${esc(r.tls)}</strong><small>${esc(r.ip)}:${Number(r.port)} · Configured backup · Not automatically health-verified</small></div><div class="rg-actions" style="margin-top:0"><button type="button" class="btn rg-backup-edit" data-id="${esc(r.id)}">Edit</button><button type="button" class="btn rg-backup-delete" data-id="${esc(r.id)}">Remove</button></div></div>`).join(''):'<div class="empty">No ResolvGuard backup endpoints configured. Preferred WAN resolvers are managed in ASUS WAN settings.</div>';
    syncConfigControls();
  }
  // Reading a page or opening a tab must never issue an ASUS firmware apply.
  // The router publishes this RAM-only snapshot after installs, scheduled
  // checks and successful SSH/WebUI configuration commits. Fetch it without
  // caching, preserving existing revision checks after a confirmed write.
  async function loadConfig(afterRevision=0){
    if(state.configLoading)return false;
    state.configLoading=true;state.configFresh=false;syncConfigControls();
    try{
      const deadline=Date.now()+6000;
      let current=null;
      do {
        try {
          const d=await load('/ext/ResolvGuard/config.htm');
          if(d.kind!=='configuration'||!Number.isSafeInteger(d.revision)||d.revision<1)
            throw Error('Invalid configuration revision');
          if(d.revision>afterRevision){current=d;break;}
        } catch(e) { /* Snapshot may not have been published yet. */ }
        await new Promise(resolve=>setTimeout(resolve,750));
      } while(Date.now()<deadline);
      if(!current)throw Error(afterRevision>0?
        'The router confirmed the save but did not publish a newer configuration snapshot. Editing is disabled.':
        'No router configuration snapshot is available. Editing is disabled.');
      state.config=current;state.configFresh=true;
      renderSettings();renderBackups();renderChecks();
      if(afterRevision===0)$('configFeedback').hidden=true;
      return true;
    }catch(e){
      state.configFresh=false;
      configNotice(e.message||'Configuration is unavailable; changes disabled.',true);
      if(!state.config)$('settingsSummary').textContent='Configuration unavailable';
      return false;
    }finally {state.configLoading=false;syncConfigControls();}
  }
  function configPayload(parts){
    // All fields are ASCII data, not shell instructions. Values are revalidated
    // by the router using the same helpers as the SSH interface.
    if(parts.some(p=>!(/^[A-Za-z0-9_.:/@+?%=-]+$/.test(String(p)))))throw Error('Only plain ASCII DNS values are accepted');
    return String(Date.now())+String(Math.floor(Math.random()*1000)).padStart(3,'0')+'|'+parts.join('|');
  }
  async function applyConfig(parts){
    if(state.configBusy||!state.config||!state.configFresh)return;
    let payload;try{payload=configPayload(parts);}catch(e){configNotice(e.message,true);return;}
    const requestId=payload.split('|')[0];
    const previousRevision=Number(state.config.revision||0);
    const operation=String(parts[0]||'');
    const timeout=(operation==='auto-on'||operation==='monitor-on')?120000:35000;
    const operationTitle=operation.startsWith('check-')?'Updating DNS health checks':
      operation.startsWith('monitor-')?'Updating recurring DNS monitoring':
      operation.startsWith('auto-')?'Updating automatic DNS failover':'Applying ResolvGuard settings';
    controlsBusy(true);configNotice('Submitting configuration request to Merlin…');
    let received=null,finishOk=false,finishMsg='';
    try {
      if(window.parent===window || typeof window.parent.rgBeginOperation!=='function' ||
         !window.parent.rgBeginOperation(operationTitle,timeout))
        throw Error('Unable to open authenticated configuration progress.');
      if(typeof window.parent.rgProgressStage==='function') window.parent.rgProgressStage('Waiting for configuration confirmation…',15);
      if(typeof window.parent.rgRequestConfiguration!=='function' || !window.parent.rgRequestConfiguration(payload))
        throw Error('Open this page through WAN → ResolvGuard to use authenticated settings.');
      const began=Date.now();
      while(Date.now()-began<timeout){
        await new Promise(resolve=>setTimeout(resolve,1000));
        try{const d=await load('/ext/ResolvGuard/config-action.htm');if(d.requestId===requestId){received=d;break;}}catch(e){}
      }
      if(!received)throw Error('No matching response from the router. Check /tmp/resolvguard-webui-config.log; do not assume the setting was saved.');
      if(received.status!=='success')throw Error(received.message||'The router rejected the configuration request.');
      if(typeof window.parent.rgProgressStage==='function') window.parent.rgProgressStage('Router confirmed the save. Refreshing settings…',95);
      configNotice(received.message||'Configuration saved');
      const snapshotOk=await loadConfig(previousRevision);
      if(!snapshotOk)
        configNotice('Router confirmed the save, but the new configuration snapshot is unavailable. Further edits are disabled until refreshed.',true);
      await refresh();
      resetBackup();
      if(snapshotOk&&operation.startsWith('check-'))resetCheck();
      finishOk=snapshotOk;
      finishMsg=snapshotOk?'Configuration saved and refreshed.':'Saved, but the refreshed configuration is unavailable.';
    }catch(e){finishMsg=e.message||'Configuration request failed.';configNotice(finishMsg,true);}finally{
      controlsBusy(false);
      try{if(window.parent!==window&&typeof window.parent.rgEndOperation==='function')
        window.parent.rgEndOperation(finishOk,finishMsg,!!received);}catch(e){}
      // The firmware may keep its 'Complete' overlay after the action has
      // already finished. Never leave a blocking spinner over the dashboard.
      try { if(window.parent!==window && typeof window.parent.rgFinishConfiguration==='function') window.parent.rgFinishConfiguration(); }catch(e){}
    }
  }
  function updateNotice(message,kind=''){
    const e=$('scriptUpdateFeedback');e.textContent=message;e.className='desc '+kind;
  }
  async function scriptUpdate(mode){
    if(state.configBusy||!state.configFresh||!state.config?.script)return;
    const script=state.config.script;
    if(mode==='script-install'){
      if(!state.updateAvailable)return;
      const target='v'+state.updateVersion+(script.channel==='development'?'_'+state.updateBuild:'');
      if(!confirm('Install ResolvGuard '+target+' from the '+script.channel+' channel?\n\nThis replaces the installed script and WebUI ASP with GitHub copies. Local edits to these two files will be overwritten; saved DNS settings are preserved.'))return;
    }
    const parts=mode==='script-check'?['script-check']:
      ['script-install',state.updateVersion].concat(script.channel==='development'?[state.updateBuild]:[]);
    const payload=configPayload(parts),requestId=payload.split('|')[0];
    state.updateBusy=true;controlsBusy(true);
    $('scriptReload').hidden=true;
    if(mode==='script-check'){
      state.updateAvailable=false;$('scriptInstall').hidden=true;
    }
    updateNotice(mode==='script-check'?'Checking '+script.channel+' for updates…':'Installing verified script update…');
    let result=null,finishOk=false,finishMsg='';
    try{
      const title=mode==='script-check'?'Checking ResolvGuard updates':'Installing ResolvGuard update';
      const timeout=mode==='script-install'?240000:120000;
      if(window.parent===window||typeof window.parent.rgBeginOperation!=='function'||
         !window.parent.rgBeginOperation(title,timeout))
        throw Error('Unable to open authenticated update progress.');
      if(typeof window.parent.rgProgressStage==='function') window.parent.rgProgressStage('Waiting for the selected update channel…',15);
      if(typeof window.parent.rgRequestConfiguration!=='function'||!window.parent.rgRequestConfiguration(payload))
        throw Error('Open WAN → ResolvGuard to use authenticated updates.');
      const started=Date.now();
      while(Date.now()-started<timeout){
        await new Promise(resolve=>setTimeout(resolve,1000));
        try{const d=await load('/ext/ResolvGuard/config-action.htm');if(d.requestId===requestId){result=d;break;}}catch(e){}
      }
      if(!result)throw Error('No matching router response. Inspect the installed version in SSH before retrying.');
      if(result.channel!==script.channel)throw Error('Update channel changed. Refresh and check again.');
      const availableVersion=String(result.latestVersion||''),availableBuild=String(result.latestBuild||'');
      if(typeof window.parent.rgProgressStage==='function') window.parent.rgProgressStage('Router returned an update result. Verifying…',95);
      if(result.status==='available'&&mode==='script-check'){
        if(!/^\d+(\.\d+){1,3}$/.test(availableVersion)||
           (script.channel==='development'&&!/^\d{8,14}$/.test(availableBuild)))throw Error('Invalid remote version.');
        state.updateVersion=availableVersion;state.updateBuild=availableBuild;state.updateAvailable=true;
        $('scriptInstall').hidden=false;
        updateNotice('Available: v'+availableVersion+(script.channel==='development'?'_'+availableBuild:'')+'.','success');
      }else if(result.status==='current'&&mode==='script-check'){
        state.updateAvailable=false;updateNotice('ResolvGuard is up to date.','success');
      }else if(result.status==='updated'&&mode==='script-install'){
        state.updateAvailable=false;$('scriptInstall').hidden=true;$('scriptReload').hidden=false;
        updateNotice('Update installed and verified. Reload the WebUI to use the new version.','success');
      }else throw Error(result.message||'The router rejected the update request.');
      finishOk=true;
      finishMsg=mode==='script-install'?'Update installed and verified. Reload WebUI to use it.':
        (result.status==='available'?'Update available.':'Update check complete.');
    }catch(e){
      if(mode==='script-install'){state.updateAvailable=false;$('scriptInstall').hidden=true;}
      finishMsg=e.message||'Update check failed.';updateNotice(finishMsg,'error');
    }finally{
      state.updateBusy=false;controlsBusy(false);
      try{if(window.parent!==window&&typeof window.parent.rgEndOperation==='function')
        window.parent.rgEndOperation(finishOk,finishMsg,!!result);}catch(e){}
      try{if(window.parent!==window&&typeof window.parent.rgFinishConfiguration==='function')window.parent.rgFinishConfiguration();}catch(e){}
    }
  }
  $('rgMonitoringToggle').addEventListener('click',()=>submitToggle('monitor'));
  $('rgFailoverToggle').addEventListener('click',()=>submitToggle('auto'));
  $('checkReset').addEventListener('click',resetCheck);
  $('checkCountMode').addEventListener('change',()=>{$('checkExactField').hidden=$('checkCountMode').value!=='EXACT';});
  $('checkSave').addEventListener('click',saveCheck);
  $('rgPolicyReview').addEventListener('click',openPolicyReview);
  $('rgPolicyCancel').addEventListener('click',closePolicyReview);
  $('rgPolicyConsent').addEventListener('change',syncConfigControls);
  $('rgPolicyApprove').addEventListener('click',submitPolicyApproval);
  $('scriptCheck').addEventListener('click',()=>scriptUpdate('script-check'));
  $('scriptInstall').addEventListener('click',()=>scriptUpdate('script-install'));
  $('scriptReload').addEventListener('click',()=>window.parent.location.reload());
  $('backupReset').addEventListener('click',resetBackup);
  $('backupSave').addEventListener('click',()=>{
    const id=$('backupId').value.trim(),ip=$('backupIp').value.trim(),tls=$('backupTls').value.trim(),port=$('backupPort').value.trim();
    if(!/^[A-Za-z0-9_-]{1,32}$/.test(id)||/^wan[0-9]+$/.test(id)||!ip||!tls||!/^\d{1,5}$/.test(port)||Number(port)<1||Number(port)>65535){configNotice('Enter a valid backup ID, IP, TLS name and port.',true);return;}
    applyConfig([state.editingBackupId?'backup-edit':'backup-add',id,ip,tls,port]);
  });
  document.addEventListener('click',e=>{
    const editCheck=e.target.closest('.rg-check-edit');if(editCheck){
      const x=state.config?.policy?.checks?.find(c=>c.name===editCheck.dataset.host&&c.type===editCheck.dataset.type);if(!x)return;
      state.editingCheckKey=x.name+'/'+x.type;
      const repair=!supportedCheckTypes.has(x.type);
      $('checkHost').value=x.name;$('checkType').value=repair?(x.type==='AAAAA'?'AAAA':'A'):x.type;
      $('checkHost').readOnly=true;$('checkType').disabled=!repair;
      $('checkRcode').value=x.rcode;$('checkExpected').value=x.expected||'-';
      if(x.minAnswers==='ANY'||x.minAnswers==='AT_LEAST_1'){$('checkCountMode').value=x.minAnswers;$('checkExactField').hidden=true;}
      else{$('checkCountMode').value='EXACT';$('checkExactField').hidden=false;$('checkExact').value=x.minAnswers;}
      $('checkEditorTitle').textContent=repair?'Repair unsupported DNS record type':'Edit DNS health check';
      $('checkEditorMode').textContent=repair?'Replace unsupported '+x.type+' with a recognized DNS record type':x.name+' · '+x.type;
      $('checkSave').textContent=repair?'Repair health check':'Update health check';return;
    }
    const delCheck=e.target.closest('.rg-check-delete');if(delCheck){
      const name=delCheck.dataset.host,type=delCheck.dataset.type;
      if(confirm('Remove DNS health check '+name+' ('+type+')? This may require policy reapproval.'))applyConfig(['check-delete',name,type]);return;
    }
    const setting=e.target.closest('.rg-save-setting');if(setting){const key=setting.dataset.setting;const val=$('s_'+key).value;
      if(!/^\d+$/.test(val)){configNotice('Enter a valid numeric value.',true);return;}
      const options=settingsDefs[key]?.[1];if(!options)return;
      const v=Number(val);if(options.length===2?(v<options[0]||v>options[1]):!options.includes(v)){configNotice('Value outside allowed range.',true);return;}
      applyConfig(['setting',key,val]);return;}
    const preset=e.target.closest('[data-preset]');if(preset){if(confirm('Add both endpoints of this backup resolver preset?'))applyConfig(['preset',preset.dataset.preset]);return;}
    const edit=e.target.closest('.rg-backup-edit');if(edit){const r=state.config?.backups?.find(x=>x.id===edit.dataset.id);if(!r)return;
      state.editingBackupId=r.id;$('backupId').value=r.id;$('backupId').disabled=true;$('backupIp').value=r.ip;$('backupTls').value=r.tls;$('backupPort').value=r.port;
      $('backupMode').textContent='Editing '+r.id;$('backupSave').textContent='Update resolver';return;}
    const remove=e.target.closest('.rg-backup-delete');if(remove&&confirm('Remove backup resolver '+remove.dataset.id+'? This may require a new policy approval.'))applyConfig(['backup-delete',remove.dataset.id]);
  });
  resetCheck();loadConfig();
  $('runHealthCheck').addEventListener('click',runManualHealthCheck);
  $('runDNSSEC').addEventListener('click',runDNSSECDiagnostics);
  $('manualClose').addEventListener('click',()=>{$('manualPanel').hidden=true;});
  $('period').addEventListener('change',e=>{state.period=e.target.value;renderHistory();});
  $('inspectorClose').addEventListener('click',closeInspector);$('inspectBackdrop').addEventListener('click',closeInspector);
  document.addEventListener('keydown',e=>{if(e.key==='Escape')closeInspector();});
  setInterval(()=>{
    const d=state.snapshot;const period=Number(d?.scheduleMinutes||1)*60;
    $('statCountdown').textContent=d?.mode==='inactive'?'OFF':d?.lastEnd&&!isStale(d)?Math.max(0,Math.floor((Date.parse(d.lastEnd)+period*1000-Date.now())/1000))+'s':'—';
    if(d?.mode==='inactive'){$('feedStatus').textContent='ROUTER FEED · MONITORING OFF';$('feedStatus').classList.remove('demo');}
    else if(d&&isStale(d)){$('feedStatus').textContent='ROUTER FEED · STALE';$('feedStatus').classList.add('demo');}
    if(d)syncWaveSignal(d,state.feedConnected);
  },1000);
  setInterval(refresh,8000);
  renderPaths();refresh();
})();

</script>
</template>
</body>
</html>
