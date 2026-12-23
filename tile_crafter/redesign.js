/* Tile Crafter compact inspector adapter. The legacy form remains in the DOM off-screen so the existing Ruby bridge and geometry engine continue to own settings and validation. */
(function(){
"use strict";
var root=document.getElementById("tc-redesign-root");
if(!root)return;
var SHELL="<section class=\"app\" id=\"app\" aria-label=\"Tile Crafter compact inspector\">\n<header class=\"titlebar\"><img class=\"brand\" src=\"logo.svg?v=1.1215.0931\" alt=\"\" aria-hidden=\"true\"><span class=\"app-title\">Tile Crafter</span><div class=\"title-actions\"><button class=\"icon-btn\" id=\"collapse\" title=\"Collapse panel\" aria-label=\"Collapse panel\"><svg viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\"><path d=\"M4 8h8\"/></svg></button><button class=\"icon-btn\" id=\"close\" title=\"Close panel\" aria-label=\"Close panel\"><svg viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\"><path d=\"m5 5 6 6M11 5l-6 6\"/></svg></button></div></header>\n<div class=\"modebar\"><button class=\"mode-select\" id=\"mode-open\" aria-haspopup=\"dialog\"><span id=\"mode-icon\"></span><span id=\"mode-name\">Tiles</span><svg class=\"chev\" viewBox=\"0 0 12 12\" fill=\"none\" stroke=\"currentColor\"><path d=\"m3 4.5 3 3 3-3\"/></svg></button><button class=\"preset-open\" id=\"presets-open\"><svg viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\"><path d=\"M4 2.5h8v11l-4-2.7L4 13.5Z\"/></svg>Presets</button></div>\n<div class=\"selection\" id=\"selection\"><i class=\"dot\"></i><span id=\"selection-label\">1 face selected</span><span class=\"area\" id=\"selection-area\">12.6 m²</span></div>\n<div class=\"preview-region\"><div class=\"preview-top\"><canvas id=\"surface\" aria-label=\"Schematic surface preview\"></canvas><span class=\"preview-label\" id=\"preview-label\">Schematic preview</span><button class=\"icon-btn preview-orbit\" id=\"rotate-preview\" title=\"Rotate preview\" aria-label=\"Rotate preview\"><svg viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\"><path d=\"M12.5 5A5 5 0 1 0 13 10M12.5 1.5v4h-4\"/></svg></button></div><button class=\"pattern-select\" id=\"pattern-open\" aria-haspopup=\"dialog\"><strong id=\"pattern-name\">Square grid</strong><span class=\"pattern-kind\">Pattern</span><svg class=\"chev\" viewBox=\"0 0 12 12\" fill=\"none\" stroke=\"currentColor\"><path d=\"m3 4.5 3 3 3-3\"/></svg></button></div>\n<nav class=\"tabs\" role=\"tablist\" aria-label=\"Surface settings\"><button class=\"tab active\" role=\"tab\" aria-selected=\"true\" aria-controls=\"settings-panel\" id=\"tab-layout\" data-tab=\"layout\">Layout</button><button class=\"tab\" role=\"tab\" aria-selected=\"false\" aria-controls=\"settings-panel\" id=\"tab-material\" data-tab=\"material\" tabindex=\"-1\">Material</button><button class=\"tab\" role=\"tab\" aria-selected=\"false\" aria-controls=\"settings-panel\" id=\"tab-details\" data-tab=\"details\" tabindex=\"-1\">Details</button></nav>\n<div class=\"content\" id=\"settings-panel\" role=\"tabpanel\" aria-labelledby=\"tab-layout\" tabindex=\"0\"></div>\n<footer class=\"footer\"><div class=\"actions\"><button class=\"secondary\" id=\"preview\" aria-pressed=\"false\"><svg viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\"><path d=\"M1.5 8s2.4-4 6.5-4 6.5 4 6.5 4-2.4 4-6.5 4S1.5 8 1.5 8Z\"/><circle cx=\"8\" cy=\"8\" r=\"1.8\"/></svg><span>Preview</span></button><button class=\"primary\" id=\"generate\"><span>Generate tiles</span><svg viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"1.5\"><path d=\"M3 8h10M9 4l4 4-4 4\"/></svg></button></div><div class=\"progress\" id=\"progress\" hidden><i></i></div><div class=\"footer-note\"><span id=\"footer-status\">Ready to generate</span><button class=\"text-btn\" id=\"load-selection\">Load from selection</button></div></footer>\n<div class=\"overlay\" id=\"overlay\" role=\"dialog\" aria-modal=\"true\" aria-labelledby=\"overlay-title\" hidden><div class=\"overlay-head\"><button class=\"icon-btn\" id=\"overlay-back\" aria-label=\"Back to settings\"><svg viewBox=\"0 0 16 16\" fill=\"none\" stroke=\"currentColor\"><path d=\"m9 4-4 4 4 4\"/></svg></button><strong id=\"overlay-title\"></strong><span class=\"count\" id=\"overlay-count\"></span></div><div class=\"overlay-scroll\" id=\"overlay-body\"></div><div class=\"overlay-foot\" id=\"overlay-foot\"></div></div>\n<div class=\"toast\" id=\"toast\" role=\"status\" hidden></div>\n<div class=\"empty-view\" id=\"closed\" hidden><span>Panel closed</span><button class=\"secondary\" id=\"reopen\">Reopen Tile Crafter</button></div>\n</section>";
root.innerHTML=SHELL;

/* ------------------------------------------------------------------------- */
/* Compact surface inspector.                                                */
/*                                                                           */
/* The old form stays mounted off-screen and remains the source of truth.      */
/* This adapter deliberately talks to its existing callbacks rather than      */
/* duplicating Ruby payload construction or geometry validation.               */
/* ------------------------------------------------------------------------- */
var tcApp=root.querySelector('#app'),tcTab='layout',tcOverlayOpener=null,tcToastTimer=null,tcRenderTimer=null,tcInvalidCompactFields={},tcTheme='system',tcThemeMedia=null;
var tcModeNames={tile:'Tiles',stone:'Stone',panel:'Panels',terrain:'Terrain',road:'Roads',roof:'Roof'};
function tcIcon(path){return '<svg class="sm-icon" viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">'+path+'</svg>';}
var tcModeIcons={
  tile:'<svg class="sm-icon" viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.4"><rect x="3" y="3" width="5.5" height="5.5" rx=".5"/><rect x="11.5" y="3" width="5.5" height="5.5" rx=".5"/><rect x="3" y="11.5" width="5.5" height="5.5" rx=".5"/><rect x="11.5" y="11.5" width="5.5" height="5.5" rx=".5"/></svg>',
  stone:'<svg class="sm-icon" viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linejoin="round"><path d="m4 4 7-2 6 5-1 8-8 3-6-6Z M4 4l5 7 8-4M9 11l-1 7"/></svg>',
  panel:'<svg class="sm-icon" viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.4"><path d="M3 3h3v14H3zM9 3h3v14H9zM15 3h2v14h-2z"/></svg>',
  terrain:'<svg class="sm-icon" viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linejoin="round"><path d="m2 16 5-9 3 5 3-9 5 13ZM11 9l2 1 1.5-2.5"/></svg>',
  road:'<svg class="sm-icon" viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round"><path d="M6 2 2 18M14 2l4 16M10 3v3m0 3v3m0 3v2"/></svg>',
  roof:'<svg class="sm-icon" viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round"><path d="m2 10 8-7 8 7M5 9v8h10V9M7 6l8 7M10 3l7 7M4 8l9 8"/></svg>'
};
Object.keys(tcModeIcons).forEach(function(mode){var svg=tcModeIcons[mode];tcModeIcons[mode]=tcIcon(svg.slice(svg.indexOf('>')+1,svg.lastIndexOf('</svg>')));});
function tc$(id){return document.getElementById(id);}
function tcEsc(v){return String(v==null?'':v).replace(/[&<>"']/g,function(c){return {'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c];});}
function tcThemeIsValid(theme){return ['light','dark','system'].indexOf(theme)>=0;}
function tcThemePrefersDark(){try{return !!(window.matchMedia&&window.matchMedia('(prefers-color-scheme: dark)').matches);}catch(ignore){return false;}}
function tcReadTheme(){try{var stored=window.localStorage&&window.localStorage.getItem('tile-crafter-theme');if(tcThemeIsValid(stored))return stored;}catch(ignore){}return 'system';}
function tcApplyTheme(theme,persist){if(!tcThemeIsValid(theme))theme='system';tcTheme=theme;var dark=theme==='dark'||theme==='system'&&tcThemePrefersDark();root.setAttribute('data-theme',theme);root.classList.toggle('tc-theme-dark',dark);root.classList.toggle('tc-theme-light',!dark);root.style.colorScheme=dark?'dark':'light';if(persist)try{if(window.localStorage)window.localStorage.setItem('tile-crafter-theme',theme);}catch(ignore){}}
function tcWatchTheme(){try{var media=window.matchMedia&&window.matchMedia('(prefers-color-scheme: dark)');if(!media)return;tcThemeMedia=media;var update=function(){if(tcTheme==='system')tcApplyTheme('system',false);};if(media.addEventListener)media.addEventListener('change',update);else if(media.addListener)media.addListener(update);}catch(ignore){}}
function tcThemeLabel(){return tcTheme.charAt(0).toUpperCase()+tcTheme.slice(1);}
function tcSetTheme(theme){
  tcApplyTheme(theme,true);tcRenderSettings();
  var overlay=tc$('overlay'),selected;
  if(overlay&&!overlay.hidden&&tc$('overlay-title').textContent==='Settings'){
    tc$('overlay-body').innerHTML=tcSettingsBody();
    selected=tc$('overlay-body').querySelector('[data-theme="'+tcTheme+'"]');
  }else selected=tc$('tc-theme-'+tcTheme);
  if(selected&&selected.focus)selected.focus();tcSyncToast('Theme: '+tcThemeLabel());
}
function tcLegacy(id){return document.getElementById(id);}
function tcNum(id,fb){var e=tcLegacy(id),v=e?parseFloat(e.value):NaN;return isNaN(v)?fb:v;}
function tcBool(id,fb){var e=tcLegacy(id);return e?!!e.checked:!!fb;}
function tcUnit(){return (window.S&&S.unit)||'mm';}
function tcDispatch(e,type){if(!e)return;e.dispatchEvent(new Event(type||'input',{bubbles:true}));}
function tcCall(name,args){if(typeof window[name]==='function')return window[name].apply(window,args||[]);}
function tcBindValue(bind){
  if(bind==='joint_recess')return tcRecessValue();
  if(bind.indexOf('custom_')===0)return tcCustomValue(bind.slice(7));
  if(bind==='offset_ratio')return Math.round((S.offset_ratio||0)*100);
  if(bind==='offset_ratio_y')return Math.round((S.offset_ratio_y||0)*100);
  if(bind==='joint')return tcBool('stone_grass',false)?'grass':(tcNum('grout_fill',0)>0?'grout':'open');
  if(bind==='edge')return tcNum('corner_r',0)<=0?'crisp':(tcBool('round_edge',false)?'bullnose':'chamfer');
  if(bind==='panel_edge')return tcNum('panel_bevel',0)<=0?'crisp':(tcBool('panel_round',false)?'bullnose':'chamfer');
  if(bind==='orientation')return S.orient==='v'?'v':'h';
  if(bind==='panel_orient')return S.panelOrient==='h'?'h':'v';
  if(bind==='scheme')return S.color_scheme||'original';
  if(bind==='color')return '#'+(window.r2h?r2h.apply(null,S.mode==='terrain'?S.terrain_rgb:S.tile_rgb):'D5D0C4');
  if(bind==='color2')return window.r2h?r2h.apply(null,S.tile2_rgb):'#C46234';
  if(bind==='color3')return window.r2h?r2h.apply(null,S.tile3_rgb):'#787D82';
  if(bind==='grout_color')return window.r2h?r2h.apply(null,S.grout_rgb):'#827F78';
  if(bind==='seed')return S.stoneSeed||0;
  if(bind==='curb_side')return S.curbSide==='external'?'external':'internal';
  if(bind==='curb_profile')return S.curbProfile||'curb_half_battered';
  if(bind==='panel_projection')return tcNum('panel_projection',19);
  if(bind==='stone_scale')return tcNum('stone_scale',40);
  if(bind==='stone_scale_mm')return +(stoneSizeMm()*(S.mmFactor||1)).toFixed(S.decimals==null?1:S.decimals);
  return tcLegacy(bind)?tcLegacy(bind).value:'';
}
function tcUnitFor(bind){return bind==='terrain_res'||bind==='terrain_octaves'||bind==='seed'?'':(bind==='shade_count'?'':tcUnit());}
// The numeric form retains exact values for geometry, sliders and presets.
// Visible length fields are parsed/formatted by SketchUp, including fractions,
// architectural notation, decimal separators, yards and model precision.
var tcLengthCache={},tcLengthEpoch=0,tcLengthRequests={},tcLengthFormatTimer=null;
function tcIsLength(bind){return ['tile_w','tile_h','depth','grout','corner_r','panel_bevel','roof_overhang','stone_scale_mm','offset_x','offset_y','tex_span_w','tex_span_h','terrain_height','terrain_feature','terrain_size','panel_member_w','panel_projection','panel_pitch','panel_gap','panel_reveal','panel_rail_top','panel_rail_bottom','panel_wainscot_h','curb_batter','joint_recess'].indexOf(bind)>=0;}
function tcLengthMm(bind,value){return Number(value)/(['corner_r','panel_bevel'].indexOf(bind)>=0?1:(S.mmFactor||1));}
function tcLengthNumber(bind,mm){return Number(mm)*(['corner_r','panel_bevel'].indexOf(bind)>=0?1:(S.mmFactor||1));}
function tcLengthKey(mm){return Number(mm).toPrecision(15);}
function tcFormatVisibleLengths(){
  if(!S.nativeLengths||typeof Bridge==='undefined')return;
  clearTimeout(tcLengthFormatTimer);
  tcLengthFormatTimer=setTimeout(function(){
    var epoch=tcLengthEpoch,fields=root.querySelectorAll('[data-native-length]'),values={},waiting=[],count=0,formatted=false;
    for(var i=0;i<fields.length;i++){
      var field=fields[i],bind=field.getAttribute('data-bind');
      if(tcInvalidCompactFields[tcCompactKey(bind)]||document.activeElement===field)continue;
      var mm=tcLengthMm(bind,tcBindValue(bind)),key=tcLengthKey(mm),text=tcLengthCache[key];
      if(text!=null){
        field.value=text;field.setAttribute('data-length-valid',text);formatted=true;
        continue;
      }
      var id='v'+count++;values[id]=mm;waiting.push({id:id,field:field,mm:mm});
    }
    if(formatted)tcSyncButtons();
    if(!count)return;
    Bridge.get('format_lengths',values).then(function(result){
      if(epoch!==tcLengthEpoch)return;
      for(var j=0;j<waiting.length;j++){
        var item=waiting[j],entry=result&&result[item.id];if(!entry)continue;
        tcLengthCache[tcLengthKey(item.mm)]=entry.text;
        var box=item.field,bind=box.getAttribute('data-bind');
        if(root.contains(box)&&document.activeElement!==box&&!tcInvalidCompactFields[tcCompactKey(bind)]&&Math.abs(tcLengthMm(bind,tcBindValue(bind))-item.mm)<1e-8){box.value=entry.text;box.setAttribute('data-length-valid',entry.text);}
      }
      tcSyncButtons();
    },function(error){showError('Could not format model lengths: '+String(error));});
  },0);
}
function tcParseNativeLength(target,commit){
  var bind=target.getAttribute('data-bind'),scope=tcCompactScope(),key=scope+'|'+bind,raw=String(target.value||'').trim(),epoch=tcLengthEpoch;
  var previous=tcLengthRequests[key];
  if(previous)previous.finish();
  if(raw===target.getAttribute('data-length-valid')){
    tcForgetCompactError(bind);target.removeAttribute('aria-invalid');tcSyncButtons();
    return;
  }
  tcRememberCompactError(target);target.setAttribute('aria-invalid','true');tcSyncButtons();
  var request={epoch:epoch,scope:scope};
  request.promise=new Promise(function(resolve){
    request.finish=function(){
      clearTimeout(request.timer);
      if(tcLengthRequests[key]===request)delete tcLengthRequests[key];
      resolve();
    };
  });
  tcLengthRequests[key]=request;
  function isCurrent(){return epoch===tcLengthEpoch&&scope===tcCompactScope()&&tcLengthRequests[key]===request;}
  request.timer=setTimeout(function(){
    Bridge.get('parse_length',raw).then(function(result){
      try{
        if(!isCurrent())return;
        var field=tc$('tc-f-'+bind),saved=tcInvalidCompactFields[key];
        if(!saved||saved.raw.trim()!==raw)return;
        var limits=field||target,value=result&&result.ok?tcLengthNumber(bind,result.mm):NaN;
        var min=Number(limits.getAttribute('min')),max=limits.getAttribute('max');
        if(!isFinite(value)||value<min-1e-8||(max!=null&&value>Number(max)+1e-8)){tcSyncButtons();return;}
        tcForgetCompactError(bind);tcLengthCache[tcLengthKey(result.mm)]=result.text;
        if(field){field.removeAttribute('aria-invalid');field.setAttribute('data-length-valid',raw);}
        tcSetBinding(bind,value,'number');
        tcFormatVisibleLengths();tcSyncButtons();
      }finally{request.finish();}
    },function(error){
      if(isCurrent())showError('Could not read model length: '+String(error));
      request.finish();
    });
  },commit?0:150);
}
function tcPendingLengths(){
  var scope=tcCompactScope(),pending=[];
  Object.keys(tcLengthRequests).forEach(function(key){
    var request=tcLengthRequests[key];
    if(request.scope===scope&&request.epoch===tcLengthEpoch)pending.push(request.promise);
  });
  if(pending.length)return Promise.all(pending).then(tcPendingLengths);
  return null;
}
window.tcPendingLengths=tcPendingLengths;
function tcNumBox(bind,unit,min,max,step,label){
  var v=tcBindValue(bind),attrs=' data-bind="'+tcEsc(bind)+'"';
  var minimumMm={tile_w:1,tile_h:1,depth:1,grout:0,panel_member_w:5,panel_projection:1,panel_pitch:10,panel_gap:0,panel_reveal:0,panel_wainscot_h:100,terrain_height:0,terrain_feature:10,terrain_size:1000,tex_span_w:1,tex_span_h:1,offset_x:0,offset_y:0,curb_batter:0,roof_overhang:0};
  if(Object.prototype.hasOwnProperty.call(minimumMm,bind)){
    min=minimumMm[bind]*(S.mmFactor||1);
    if(max==null||max==='')max=100000*(S.mmFactor||1);
    if(step!=null&&step!=='any'&&isFinite(Number(step)))step=Number(step)*(S.mmFactor||1);
  }
  if(min!=null)attrs+=' min="'+tcEsc(min)+'"';if(max!=null&&max!=='')attrs+=' max="'+tcEsc(max)+'"';if(step!=null)attrs+=' step="'+tcEsc(step)+'"';
  var nativeLength=S.nativeLengths&&tcIsLength(bind),text=nativeLength?(tcLengthCache[tcLengthKey(tcLengthMm(bind,v))]||String(v)+' '+(['corner_r','panel_bevel'].indexOf(bind)>=0?'mm':tcUnit())):v;
  if(nativeLength)attrs+=' data-native-length="true" data-length-valid="'+tcEsc(text)+'"';
  return '<div class="number-shell"><input type="'+(nativeLength?'text':'number')+'" id="tc-f-'+tcEsc(bind)+'" aria-label="'+tcEsc(label||bind)+'"'+attrs+' value="'+tcEsc(text)+'"><span>'+tcEsc(nativeLength?'':unit||'')+'</span></div>';
}
function tcNumber(bind,label,unit,min,max,step){return '<div><label class="input-label" for="tc-f-'+tcEsc(bind)+'">'+tcEsc(label)+'</label>'+tcNumBox(bind,unit,min,max,step,label)+'</div>';}
function tcRowNumber(bind,label,unit,min,max,step){return '<div class="row"><label for="tc-f-'+tcEsc(bind)+'">'+tcEsc(label)+'</label>'+tcNumBox(bind,unit,min,max,step,label)+'</div>';}
function tcRange(bind,label,min,max,unit,step){
  var v=tcBindValue(bind);return '<div class="row"><label for="tc-r-'+tcEsc(bind)+'">'+tcEsc(label)+'</label><div class="range-control"><input type="range" id="tc-r-'+tcEsc(bind)+'" data-range-bind="'+tcEsc(bind)+'" min="'+tcEsc(min)+'" max="'+tcEsc(max)+'" step="'+tcEsc(step==null?1:step)+'" value="'+tcEsc(v)+'">'+tcNumBox(bind,unit,min,max,step,label)+'</div></div>';
}
function tcToggle(bind,label){return '<div class="row"><label for="tc-t-'+tcEsc(bind)+'">'+tcEsc(label)+'</label><input type="checkbox" class="toggle" role="switch" id="tc-t-'+tcEsc(bind)+'" data-toggle-bind="'+tcEsc(bind)+'" '+(tcBool(bind,false)?'checked':'')+'></div>';}
function tcSelect(bind,label,values){var v=tcBindValue(bind),h='<div class="row"><label for="tc-s-'+tcEsc(bind)+'">'+tcEsc(label)+'</label><select class="row-select" id="tc-s-'+tcEsc(bind)+'" data-select-bind="'+tcEsc(bind)+'">';for(var i=0;i<values.length;i++)h+='<option value="'+tcEsc(values[i][0])+'" '+(String(v)===String(values[i][0])?'selected':'')+'>'+tcEsc(values[i][1])+'</option>';return h+'</select></div>';}
function tcSegment(bind,label,values){var v=tcBindValue(bind),h='<div class="row"><span>'+tcEsc(label)+'</span><div class="segmented" role="group" aria-label="'+tcEsc(label)+'">';for(var i=0;i<values.length;i++)h+='<button type="button" class="segment '+(String(v)===String(values[i][0])?'active':'')+'" data-segment-bind="'+tcEsc(bind)+'" data-segment-value="'+tcEsc(values[i][0])+'" aria-pressed="'+(String(v)===String(values[i][0])?'true':'false')+'">'+tcEsc(values[i][1])+'</button>';return h+'</div></div>';}
function tcDetail(title,value,body,open){return '<details '+(open?'open':'')+'><summary>'+tcEsc(title)+'<span class="summary-value">'+tcEsc(value||'')+'</span></summary><div class="details-body">'+body+'</div></details>';}
function tcSection(title,action){return '<div class="section-head"><span>'+tcEsc(title)+'</span>'+(action||'')+'</div>';}
function tcAction(label,action){return '<button type="button" class="text-btn" data-action="'+tcEsc(action)+'">'+tcEsc(label)+'</button>';}
function tcThemeBlock(prefix){prefix=prefix||'tc-theme-';var choices=[['light','Light'],['dark','Dark'],['system','System']],h='<section class="appearance-help" aria-label="Appearance settings"><div class="shortcut-title">Appearance</div><div class="appearance-row"><span>Theme</span><div class="segmented theme-segment" role="radiogroup" aria-label="Theme">';for(var i=0;i<choices.length;i++){var choice=choices[i],selected=tcTheme===choice[0];h+='<button type="button" class="segment '+(selected?'active':'')+'" id="'+tcEsc(prefix+choice[0])+'" data-theme="'+choice[0]+'" role="radio" aria-checked="'+(selected?'true':'false')+'">'+choice[1]+'</button>';}return h+'</div></div><p class="hint">System follows your SketchUp appearance.</p></section>';}
function tcShortcutBlock(){return '<section class="shortcut-help" aria-label="Keyboard shortcuts"><div class="shortcut-title">Keyboard shortcuts</div><div class="shortcut-list"><div class="shortcut-row"><span class="shortcut-keys"><kbd>←</kbd><kbd>→</kbd></span><span>Cycle layouts and patterns</span></div><div class="shortcut-row"><span class="shortcut-keys"><kbd>↑</kbd><kbd>↓</kbd></span><span>Cycle surface styles</span></div><div class="shortcut-row"><span class="shortcut-keys"><kbd>Shift</kbd><b>+</b><kbd>arrows</kbd></span><span>Adjust grid alignment · 5%</span></div><div class="shortcut-row"><span class="shortcut-keys"><kbd>Space</kbd></span><span>Run Preview</span></div><div class="shortcut-row"><span class="shortcut-keys"><kbd>Enter</kbd></span><span>Open pattern library</span></div></div></section>';}
function tcSettingsFooter(){return tcThemeBlock()+tcShortcutBlock();}
function tcBuildInfo(){return '<section class="appearance-help"><div class="shortcut-title">Tile Crafter</div><p class="hint" id="tc-build-info">'+(S.pluginVersion?('Version '+tcEsc(S.pluginVersion)):'Version unavailable — reopen Tile Crafter after restarting SketchUp.')+'</p></section>';}
function tcSettingsBody(){return tcBuildInfo()+tcThemeBlock('tc-setting-theme-')+'<section class="appearance-help"><div class="shortcut-title">Units</div><p class="hint">Lengths follow the model units, format and precision, including edge sizes. You can also enter a length with units, such as 1500mm or 5\'.</p></section>'+tcShortcutBlock()+'<div class="row" style="margin-top:12px;padding-top:10px;border-top:1px solid var(--line)"><span>Reset all surface settings</span><button type="button" class="secondary" data-action="reset" style="min-height:27px;padding:4px 9px">Reset</button></div>';}
function tcColorHex(type){
  if(type==='tile')return r2h.apply(null,S.tile_rgb||[235,235,230]);
  if(type==='tile2')return r2h.apply(null,S.tile2_rgb||[196,98,52]);
  if(type==='tile3')return r2h.apply(null,S.tile3_rgb||[120,125,130]);
  if(type==='terrain')return r2h.apply(null,S.terrain_rgb||[150,140,120]);
  return r2h.apply(null,S.grout_rgb||[130,127,120]);
}
function tcColorRow(type,label){return '<div class="color-row"><label for="tc-color-'+type+'">'+tcEsc(label)+'</label><input type="color" id="tc-color-'+type+'" data-color-bind="'+tcEsc(type)+'" value="'+tcColorHex(type)+'"><input class="hex" id="tc-hex-'+type+'" aria-label="'+tcEsc(label)+' hex color" data-hex-bind="'+tcEsc(type)+'" value="'+tcColorHex(type)+'" maxlength="7"><button type="button" class="icon-btn" data-eyedrop-bind="'+tcEsc(type)+'" aria-label="Sample '+tcEsc(label)+' color" title="Sample screen color">'+tcIcon('<path d="m12 3 5 5M11 4l5 5M13 7l-7 7-4 1 1-4 7-7"/>')+'</button></div>';}
function tcProfileRecords(mode){
  var selector=mode==='tile'?'#pattern_card .pat-btn':mode==='stone'?'#stone_grid .pat-btn':mode==='terrain'?'#terrain_grid .pat-btn':mode==='panel'?'#panel_grid .pat-btn':mode==='roof'?'#roof_card .pat-btn':(tc$('#road_mode_grid')?'#road_mode_grid .pat-btn':'#road_card .pat-btn');
  var nodes=document.querySelectorAll(selector),out=[];for(var i=0;i<nodes.length;i++){var b=nodes[i],id=b.getAttribute('data-layout')||b.getAttribute('data-stone')||b.getAttribute('data-terrain')||b.getAttribute('data-panel')||b.getAttribute('data-roof')||b.getAttribute('data-curb');if(!id||(mode==='tile'&&(id==='tile_curb'||id==='tile_jointed')))continue;var label=b.querySelector('.pat-name'),ratio=b.getAttribute('data-ratio');out.push({id:id,ratio:ratio==null?'0':ratio,label:label?label.textContent:id,svg:b.querySelector('svg')?b.querySelector('svg').outerHTML:''});}return out;}
function tcCurrentProfile(){var mode=S.mode||'tile',id=mode==='stone'?S.stoneType:mode==='terrain'?S.terrainType:mode==='panel'?S.panelType:mode==='roof'?S.roofType:S.layout;if(mode==='road')id=S.layout;var list=tcProfileRecords(mode),best=null;for(var i=0;i<list.length;i++){if(list[i].id!==id)continue;if(id==='grid'&&Math.abs(parseFloat(list[i].ratio)-(S.offset_ratio||0))>.01)continue;best=list[i];break;}if(!best&&id==='grid'&&list.length)return {id:id,ratio:String(S.offset_ratio||0),label:'Custom bond',svg:list[0].svg};return best||list[0]||{id:id,label:tcModeNames[mode],svg:''};}
function tcIsCurb(){return S.mode==='road'&&S.layout==='tile_curb';}
function tcIsJointed(){return S.mode==='road'&&S.layout==='tile_jointed';}
function tcLegacyLayoutHtml(){
  var mode=S.mode||'tile',profile=tcCurrentProfile(),u=tcUnit(),h='',isGrid=mode==='tile'&&S.layout==='grid';
  if(mode==='tile'||mode==='roof'||mode==='road'){
    var title=mode==='roof'?'Tile size':'Dimensions';
    h+=tcSection(title+' · '+u,tcAction('Use defaults','profile-defaults'));
    if(tcIsCurb())h+='<div class="input-grid">'+tcNumber('tile_w','Unit length',u,1,null,'any')+tcNumber('tile_h','Curb width',u,1,null,'any')+'</div>';
    else h+='<div class="input-grid">'+tcNumber('tile_w',profile.id==='tile_versailles'?'Base module':profile.id==='tile_flemish'?'Stretcher length':'Width',u,1,null,'any')+(profile.id==='tile_versailles'?'':tcNumber('tile_h',profile.id==='tile_flemish'?'Course height':'Height',u,1,null,'any'))+'</div>';
    if(mode==='tile'&&['tile_versailles','tile_flemish'].indexOf(S.layout)<0){
      var f=S.mmFactor||1,d=S.decimals==null?1:S.decimals,sz=function(mm){return +(mm*f).toFixed(d)},label=function(w,h){return sz(w)+' × '+sz(h)},sizes=S.unitCode===0?[[sz(304.8),sz(304.8),'12 × 12'],[sz(304.8),sz(609.6),'12 × 24'],[sz(609.6),sz(609.6),'24 × 24'],[sz(304.8),sz(50.8),'12 × 2']]:S.unitCode===1?[[sz(304.8),sz(304.8),'1 × 1'],[sz(304.8),sz(609.6),'1 × 2'],[sz(609.6),sz(609.6),'2 × 2'],[sz(304.8),sz(50.8),'1 × 0.17']]:[[sz(300),sz(300),label(300,300)],[sz(600),sz(600),label(600,600)],[sz(600),sz(300),label(600,300)],[sz(1200),sz(200),label(1200,200)]];
      h+='<div class="quick-sizes">';for(var i=0;i<sizes.length;i++)h+='<button type="button" class="chip '+(Math.abs(tcNum('tile_w',0)-sizes[i][0])<.01&&Math.abs(tcNum('tile_h',0)-sizes[i][1])<.01?'active':'')+'" data-size-w="'+sizes[i][0]+'" data-size-h="'+sizes[i][1]+'">'+sizes[i][2]+'</button>';h+='</div>';
    }else h+='<div style="height:10px"></div>';
    h+='<div class="input-grid">'+tcNumber('grout',mode==='roof'?'Joint gap':'Grout gap',u,0,null,'any')+tcNumber('depth',tcIsCurb()?'Curb height':'Depth',u,1,null,'any')+'</div>';
    if(mode==='tile'){
      h+='<hr class="divider">';
      if(isGrid||S.layout==='tile_wood_plank')h+=tcRange('offset_ratio','Bond stagger',0,100,'%',1);
      else h+=tcSegment('orientation','Orientation',[['h','Horizontal'],['v','Vertical']]);
      h+='<button type="button" class="material-shortcut" data-action="material"><span class="tiny-swatch" style="background:'+(S.color_scheme==='original'?'#d5d0c4':tcColorHex('tile'))+'"></span><span>'+(S.color_scheme==='original'?'Use face material':'Custom material')+'</span><svg class="chev" viewBox="0 0 12 12" fill="none" stroke="currentColor"><path d="m4 2 4 4-4 4"/></svg></button>';
    }
    if(mode==='roof')h+='<hr class="divider">'+tcRowNumber('roof_overhang','Eave projection',u,0,null,'any');
    if(tcIsCurb()){
      var cs=tcCurbProfiles();h+='<hr class="divider">'+tcSelect('curb_profile','Cross-section',cs)+tcSegment('curb_side','Side of line',[['internal','Internal'],['external','External']]);
    }
  } else if(mode==='stone'){
    h=tcSection('Stone dimensions',tcAction('Use defaults','profile-defaults'))+tcRowNumber('stone_scale_mm','Average stone size',u,50*(S.mmFactor||1),600*(S.mmFactor||1),'any')+'<div class="input-grid" style="margin-top:10px">'+tcNumber('grout','Joint gap',u,0,null,'any')+tcNumber('depth','Depth',u,1,null,'any')+'</div><hr class="divider">'+tcRange('stone_jitter','Irregularity',0,100,'%',1)+tcRange('stone_round','Round corners',0,100,'%',1)+'<div class="row"><span>Stone arrangement</span><button type="button" class="secondary" data-action="reshuffle" style="min-height:27px;padding:4px 9px">↻ Reshuffle</button></div>';
  } else if(mode==='panel'){
    var wave=S.panelType==='panel_wave',ship=S.panelType==='panel_shiplap',slat=S.panelType==='panel_slat';
    h=tcSection('Panel dimensions',tcAction('Use defaults','profile-defaults'));
    if(!wave)h+='<div class="input-grid">'+tcNumber('panel_member_w','Board width',u,1,null,'any')+'</div>';
    else h+='<div class="input-grid">'+tcNumber('panel_pitch','Wave length',u,1,null,'any')+'</div>';

    h+=tcSegment('panel_orient','Orientation',[['v','Vertical'],['h','Horizontal']]);
    if(!wave)h+='<hr class="divider">'+tcToggle('panel_fullwall','Full-wall coverage')+(tcBool('panel_fullwall',true)?'':tcRowNumber('panel_wainscot_h','Wainscot height',u,100,null,'any'));
  } else if(mode==='terrain'){
    h=tcSection('Landscape',tcAction('Use defaults','profile-defaults'))+'<div class="input-grid">'+tcNumber('terrain_height','Height',u,0,null,'any')+tcNumber('terrain_feature','Feature size',u,1,null,'any')+'</div><hr class="divider">';
    if((S.faceCount||0)<=0)h+=tcRowNumber('terrain_size','Patch size',u,1,null,'any');else h+='<p class="hint">The selected face defines the terrain boundary.</p>';
    h+=tcRowNumber('seed','Shape seed','',0,null,1)+'<div class="row"><span>Landscape shape</span><button type="button" class="secondary" data-action="reshuffle" style="min-height:27px;padding:4px 9px">↻ Reshuffle</button></div>';
  }

  return h;
}
function tcCurbProfiles(){
  var nodes=document.querySelectorAll('#curb_grid .pat-btn'),out=[];for(var i=0;i<nodes.length;i++){var id=nodes[i].getAttribute('data-curb'),name=nodes[i].querySelector('.pat-name');if(id)out.push([id,name?name.textContent:id]);}return out;
}
function tcTextureControls(){
  var has=!!S.tileTexName,u=tcUnit();
  return '<section class="texture-controls" aria-label="Image texture"><button type="button" class="image-upload" data-action="upload">'+(has?'Replace image…':'Upload image…')+'</button>'+(has?'<div class="row"><span class="texture-name">'+tcEsc(S.tileTexName)+'</span><button type="button" class="chip" data-action="remove-image">Remove</button></div>'+tcToggle('tex_span','Spread image across area')+(tcBool('tex_span',false)?'<div class="input-grid">'+tcNumber('tex_span_w','Area width',u,1,null,'any')+tcNumber('tex_span_h','Area height',u,1,null,'any')+'</div>':'')+tcToggle('randomize_texture',S.layout==='tile_wood_plank'?'Vary grain placement':'Vary texture placement')+(S.layout==='tile_wood_plank'?'<p class="hint">Grain stays along the board length.</p>':''):'')+'</section><hr class="divider">';
}
function tcMaterialHtml(){
  var mode=S.mode||'tile',scheme=S.color_scheme||'original',isScheme=mode==='tile'||mode==='stone',u=tcUnit(),h=tcSection(isScheme?'Finish source':mode==='panel'?'Panel finish':mode==='terrain'?'Terrain material':mode==='road'?'Concrete color':'Roof color',tcAction('Reset colors','finish-colors'));
  if(isScheme)h+=tcTextureControls();
  if(isScheme){var vals=[['original','From selected face'],['single','Solid color / image']];if(mode==='tile'){vals.push(['checker','Checker · A + B']);vals.push(['alt_rows','Alternating rows']);}vals.push(['random','Random · A + B + C']);h+=tcSelect('scheme','Apply material',vals);}
  var colors=['#ebeae5','#d5d0c4','#b4b49e','#c49a78','#a2765d','#787d82','#40483f'];
  h+='<div class="palette">';for(var i=0;i<colors.length;i++){var c=colors[i],active=c.toUpperCase()===tcColorHex(mode==='terrain'?'terrain':'tile').toUpperCase()&&(!isScheme||scheme!=='original');h+='<button type="button" class="swatch '+(active?'active':'')+'" style="background:'+c+'" data-swatch-bind="'+(mode==='terrain'?'terrain':'tile')+'" data-swatch-value="'+c+'" aria-label="Set tile color '+c+'" aria-pressed="'+(active?'true':'false')+'"></button>';}h+='</div>';
  if(!isScheme||scheme!=='original')h+=tcColorRow(mode==='terrain'?'terrain':'tile',isScheme?'Color A':'Color');
  if(isScheme&&(scheme==='checker'||scheme==='alt_rows'||scheme==='random'||tcBool('flemish_accent',false)))h+=tcColorRow('tile2','Color B');if(isScheme&&scheme==='random')h+=tcColorRow('tile3','Color C');
  if(isScheme&&(scheme==='checker'||scheme==='alt_rows'||scheme==='random'))h+='<div class="row"><span></span><button type="button" class="chip" data-action="swap-colors">Swap A / B</button></div>';
  if(mode!=='terrain')h+=tcRange('shade_count','Distinct shades',1,12,'',1);
  if(isScheme&&scheme==='original')h+='<p class="hint">Uses the face’s existing material. Choosing a color overrides it.</p>';
  var jointName=mode==='panel'?'Backing':mode==='stone'||S.layout==='tile_flemish'?'Mortar':mode==='road'||mode==='roof'?'Joint':'Grout';
  return h;
}
function tcOpenSection(title,value,body){return '<section class="direct-settings-section">'+tcSection(title)+body+'</section>';}
function tcLegacyDetailsHtml(){
  var mode=S.mode||'tile',h='';
  if(mode==='terrain')return tcSection('Terrain detail')+tcRange('terrain_res','Resolution',8,192,'',8)+tcRange('terrain_octaves','Detail octaves',1,7,'',1)+tcRange('terrain_persistence','Roughness',0,90,'%',1)+tcRange('terrain_ridge','Ridge',0,100,'%',1)+'<p class="hint">Higher resolution creates more geometry.</p>';
  if(tcIsCurb())return tcSection('Curb section')+tcRange('corner_r','Top arris',0,100,'mm',.5)+(S.curbProfile==='curb_half_battered'||S.curbProfile==='curb_mountable'?tcRowNumber('curb_batter','Face batter',tcUnit(),0,null,'any'):'')+tcToggle('curb_flip','Flip road face')+tcOpenSection('Randomization','Seed '+(S.stoneSeed||0),tcRowNumber('seed','Shade seed','',0,null,1)+'<button type="button" class="secondary" data-action="reshuffle">Reshuffle</button>');
  if(mode==='road')return tcSection('Pavement details')+tcRange('grout_fill','Joint fill level',0,95,'%',1)+tcRange('corner_r','Edge bevel',0,10,'mm',.5)+tcOpenSection('Alignment',tcNum('offset_x',0)+', '+tcNum('offset_y',0)+' '+tcUnit(), '<div class="input-grid">'+tcNumber('offset_x','Grid phase X',tcUnit(),0,null,'any')+tcNumber('offset_y','Grid phase Y',tcUnit(),0,null,'any')+'</div>');
  if(mode==='panel'){
    var wave=S.panelType==='panel_wave',ship=S.panelType==='panel_shiplap',slat=S.panelType==='panel_slat';
    return (wave?'<p class="hint">The wave profile uses the wavelength and projection in Layout.</p>':tcSection('Member edges')+tcRange('panel_bevel',slat?'Round over':'Edge bevel',0,slat?60:10,'mm',.5)+(ship?tcSegment('panel_edge','Edge shape',[['chamfer','Chamfer'],['bullnose','Round']]):''))+tcOpenSection('Panel details','',(!tcBool('panel_fullwall',true)&&!wave?tcToggle('panel_cap','Top cap rail'):'')+(ship?tcToggle('panel_planks','Stagger plank lengths')+tcRowNumber('seed','Arrangement seed','',0,null,1)+'<button type="button" class="secondary" data-action="reshuffle">Reshuffle planks</button>':'')+(slat?tcToggle('slat_split','Split long slats at stock lengths'):'')+(wave?'<p class="hint">This profile covers the selected face.</p>':''));
  }
  if(mode!=='roof')h+=tcOpenSection('Joints',tcBindValue('joint')==='open'?'Open':tcBindValue('joint')==='grass'?'Grass':Math.round(tcNum('grout_fill',0))+'% fill',tcSegment('joint','Joint type',[['open','Open'],['grout','Grout'],['grass','Grass']])+(tcBindValue('joint')!=='open'?tcRange('grout_fill','Fill level',0,95,'%',1):''));
  h+=tcOpenSection('Edge treatment',tcBindValue('edge')==='crisp'?'Crisp':tcBindValue('edge')==='bullnose'?'Bullnose':'Chamfer',tcSegment('edge','Profile',[['crisp','Crisp'],['chamfer','Chamfer'],['bullnose','Bullnose']])+(tcBindValue('edge')!=='crisp'?tcRange('corner_r','Edge amount',0,10,'mm',.5):'')+(mode!=='roof'?tcToggle('edge_trim','Metal trim on selected edges')+'<p class="hint">Select boundary edges in SketchUp to place trim or a tile overhang.</p>':''));
  h+=tcOpenSection('Surface detail',tcNum('relief',0)?'Relief '+tcNum('relief',0)+'%':'Flat',tcRange('relief','Surface relief',0,100,'%',1)+(mode!=='stone'?tcRange('stone_round','Round corners',0,100,'%',1):'')+(S.layout==='tile_flemish'?tcToggle('flemish_accent','Accent headers'):''));
  if(mode==='tile'&&['tile_versailles','tile_flemish'].indexOf(S.layout)<0)h+=tcOpenSection('Alignment',S.orient==='v'?'Vertical':'Horizontal',tcSegment('orientation','Orientation',[['h','Horizontal'],['v','Vertical']])+(S.layout==='grid'?'<div class="input-grid">'+tcNumber('offset_x','Grid phase X',tcUnit(),0,null,'any')+tcNumber('offset_y','Grid phase Y',tcUnit(),0,null,'any')+'</div>'+tcRange('offset_ratio_y','Bond stagger Y',0,100,'%',1):''));
  h+=tcOpenSection('Randomization','Seed '+(S.stoneSeed||0),tcRowNumber('seed','Shape / shade seed','',0,null,1)+'<button type="button" class="secondary" data-action="reshuffle">Reshuffle</button>');
  return h+'<div class="row" style="padding-top:8px"><span></span><button type="button" class="chip" data-action="reset">Reset all settings</button></div>';
}
// Construction inspector: legacy keys remain the serialization contract.
var tcSampleView='section',tcSectionFocus='';
function tcProfileDefaults(){
  if(S.mode==='tile')return tileDefaultForProfile();
  if(S.mode==='stone')return STONE_PROFILE_DEFAULTS[S.stoneType]||{};
  if(S.mode==='roof')return ROOF_DEFAULTS[S.roofType]||{};
  if(tcIsCurb())return CURB_DEFAULTS[S.curbProfile]||{};
  if(S.mode==='road')return CONCRETE_PROFILE_DEFAULTS.tile_jointed;
  return {};
}
function tcRecommendedBindings(){
  var c=tcProfileDefaults(),f=S.mmFactor||1,m=S.mode,values={};
  if(m==='panel'||m==='terrain')return values;
  values.depth=(m==='stone'?10:tcIsCurb()?c.height:c.depth)*f;
  values.grout=(m==='stone'||tcIsCurb()?c.joint:c.grout)*f;
  values.corner_r=tcIsCurb()?c.arris:(c.bevel||0);
  values.grout_color=r2h.apply(null,c.groutRgb||(m==='roof'?[90,80,72]:tcIsCurb()?(CURB_PROFILE_COLORS[S.curbProfile]||CURB_PROFILE_COLORS.curb_half_battered).groutRgb:[130,127,120]));
  values.round_edge=!!c.edgeRound;values.grout_fill=Math.round((c.fill||0)*100);
  values.relief=c.relief||0;values.stone_round=c.round||0;values.stone_grass=false;
  if(m==='stone'){values.stone_scale=c.size;values.stone_jitter=c.jitter;}
  else{values.tile_w=(tcIsCurb()?c.length:c.w)*f;values.tile_h=(tcIsCurb()?c.width:c.h)*f;}
  if(tcIsCurb()){values.curb_batter=c.batter*f;values.curb_flip=false;values.curb_side='internal';}
  if(m==='tile'){values.offset_ratio=(c.offset||0)*100;values.offset_ratio_y=0;values.offset_x=0;values.offset_y=0;values.edge_trim=false;values.flemish_accent=false;}
  if(m==='stone'||m==='roof'||(m==='road'&&!tcIsCurb()))values.edge_trim=false;
  if(m==='road'&&!tcIsCurb()){values.offset_x=0;values.offset_y=0;values.offset_ratio=0;values.offset_ratio_y=0;}
  if(m==='roof')values.roof_overhang=40*f;
  return values;
}
function tcSectionKeys(section){
  return section==='layout'?['tile_w','tile_h','stone_scale','offset_ratio','offset_ratio_y','offset_x','offset_y','curb_side']:
    section==='joints'?['grout','grout_fill','stone_grass','grout_color']:
    section==='edges'?['corner_r','round_edge','edge_trim','curb_batter','curb_flip']:
    section==='variation'?['relief','stone_round','stone_jitter','flemish_accent']:['depth','roof_overhang'];
}
function tcResetSection(section){
  var values=tcRecommendedBindings(),keys=tcSectionKeys(section);
  // Set all related legacy fields first, then trigger one preview/persistence pass.
  for(var i=0;i<keys.length;i++){var key=keys[i],v=values[key];if(v==null)continue;
    if(key==='grout_color'){S.grout_rgb=h2r(v);refreshColor('grout');}
    else if(key==='offset_ratio'||key==='offset_ratio_y')S[key]=v/100;
    else if(key==='curb_side')setCurbSide(String(v));
    else{var el=tcLegacy(key);if(el){if(typeof v==='boolean')el.checked=v;else el.value=v;}}
  }
  if(section==='layout')setBondSliders(S.offset_ratio,S.offset_ratio_y);
  for(var errorKey in tcInvalidCompactFields)if(Object.prototype.hasOwnProperty.call(tcInvalidCompactFields,errorKey)){var entry=tcInvalidCompactFields[errorKey];if(errorKey.indexOf(tcCompactScope()+'|')===0&&(keys.indexOf(entry.bind)>=0||(section==='joints'&&entry.bind==='joint_recess')||(section==='layout'&&entry.bind==='stone_scale_mm')))delete tcInvalidCompactFields[errorKey];}afterChange();tcRefresh(true);tcSyncToast('Recommended '+section+' restored');
}
function tcSettingDifferent(key,value){
  if(typeof value==='boolean')return tcBool(key,false)!==value;
  if(typeof value==='string')return String(tcBindValue(key)).toUpperCase()!==value.toUpperCase();
  return Math.abs(Number(tcBindValue(key))-value)>.02;
}
function tcInspectorSection(title,key,body){
  var values=tcRecommendedBindings(),keys=tcSectionKeys(key),changed=false,available=false;
  for(var i=0;i<keys.length;i++){var k=keys[i],v=values[k];if(v==null)continue;available=true;
    if(tcSettingDifferent(k,v))changed=true;
  }
  return '<section class="inspector-section" data-setting-section="'+key+'">'+tcSection(title,available?'<span class="section-state '+(changed?'modified':'')+'">'+(changed?'Modified':'Recommended')+'</span>'+'<button type="button" class="text-btn" data-action="section-'+key+'" aria-label="Reset '+tcEsc(title)+'">Reset</button>':'')+body+'</section>';
}
function tcJointMetrics(){
  var f=S.mmFactor||1,d=Math.max(0,tcNum('depth',10)/f),mult=S.mode==='stone'?({stone_fieldstone:.75,stone_castle:.75,stone_ledge:.5}[S.stoneType]||1):1;
  var bevel=Math.max(0,tcNum('corner_r',0)),minimum=Math.min(d,Math.max(d*(1-.95*mult),bevel+.3));
  return {depth:d,mult:mult,min:minimum*f,max:Math.max(minimum,d*(1-.01*mult))*f,factor:f};
}
function tcRecessValue(){
  var m=tcJointMetrics(),fill=tcNum('grout_fill',0)/100;
  return +Math.max(m.min,(m.depth*(1-fill*m.mult))*m.factor).toFixed(4);
}
function tcJointsHtml(){
  var roof=S.mode==='roof',curb=tcIsCurb(),stone=S.mode==='stone'||S.layout==='tile_flemish',wood=S.layout==='tile_wood_plank',name=stone?'Mortar':roof||curb||S.mode==='road'||wood?'Joint':'Grout',h=tcRowNumber('grout',wood?'Board gap':name+' width',tcUnit(),0,null,'any');
  if(!roof&&!curb){
    h+=tcSegment('joint','Fill',[['open','Open'],['grout',stone?'Mortar':'Filled'],['grass','Grass']]);
    if(tcBindValue('joint')==='grout'&&tcNum('grout',0)>0){var m=tcJointMetrics();h+=tcRowNumber('joint_recess','Recess below surface',tcUnit(),m.min,m.max,'any')+'<p class="hint">Measured from the flat face. Rounded to the nearest available fill level.</p>';}
  }
  if(roof||curb||tcBindValue('joint')!=='open')h+=tcColorRow('grout_color',name+' color');
  return tcInspectorSection('Joints','joints',h);
}
function tcEdgeChoices(){
  var choices=[['crisp','Square','M4 34V10H54'],['chamfer','Chamfer','M4 34V20L14 10H54'],['bullnose','Rounded','M4 34V22Q4 10 16 10H54']],current=tcBindValue('edge'),h='<div class="edge-choices" role="group" aria-label="Edge profile">';
  for(var i=0;i<choices.length;i++){var c=choices[i];h+='<button type="button" class="edge-choice '+(c[0]===current?'active':'')+'" data-segment-bind="edge" data-segment-value="'+c[0]+'" aria-pressed="'+(c[0]===current)+'"><svg viewBox="0 0 60 40" aria-hidden="true"><path d="'+c[2]+'"/></svg><span>'+c[1]+'</span></button>';}
  return h+'</div>'+(current!=='crisp'?tcRowNumber('corner_r',current==='bullnose'?'Edge radius':'Chamfer size','mm',0,10,.1):'');
}
/* ------------------------------------------------------------------------- */
/* Custom tile: shape picker, interlock controls and schematic.              */
/* The definition lives in S.customTile (see customTileFrom in dialog.html)   */
/* and travels to Ruby in the normal payload; TcCustomTile draws it.          */
/* ------------------------------------------------------------------------- */
var TC_SHAPES=[
  ['rectangle','Rectangle','M20 5H40V35H20Z'],
  ['rounded','Rounded','M26 5H34Q40 5 40 11V29Q40 35 34 35H26Q20 35 20 29V11Q20 5 26 5Z'],
  ['capsule','Capsule','M20 15A10 10 0 0 1 40 15V25A10 10 0 0 1 20 25Z'],
  ['arch','Arch','M20 35V15A10 10 0 0 1 40 15V35Z'],
  ['pointed','Pointed','M20 35V16L30 5L40 16V35Z'],
  ['chamfer','Chamfer','M26 5H34L40 11V29L34 35H26L20 29V11Z'],
  ['hexagon','Hexagon','M30 4L40 11V29L30 36L20 29V11Z'],
  ['diamond','Diamond','M30 4L42 20L30 36L18 20Z'],
  ['polygon','From model','M21 7L38 5L41 28L33 36L19 31Z']
];
var TC_SHAPE_ROUND={rounded:.5,arch:1,pointed:.5,chamfer:.4,hexagon:.5};
var TC_SHAPE_ROUND_LABEL={rounded:'Corner radius',arch:'Arch height',pointed:'Point height',chamfer:'Chamfer size',hexagon:'Point depth'};
function tcCustomDef(){S.customTile=customTileFrom(S.customTile);return S.customTile;}
function tcCustomValue(key){var d=tcCustomDef();return key==='round'||key==='nest'?Math.round(d[key]*100):d[key];}
function tcSetCustom(key,v){
  var d=tcCustomDef();
  if(key==='round'||key==='nest'){var n=Number(v);if(isFinite(n))d[key]=Math.max(0,Math.min(100,n))/100;}
  else if(key==='shape'){
    v=String(v);if(TcCustomTile.SHAPES.indexOf(v)<0)return;
    if(v==='polygon'&&d.points.length<3){tcSyncToast('Select a face in the model, then press Use selected face.');return;}
    d.shape=v;if(TC_SHAPE_ROUND[v]!=null)d.round=TC_SHAPE_ROUND[v];
  }
  else if(key==='facing'&&['up','alternate','down'].indexOf(String(v))>=0)d.facing=String(v);
  else if(key==='axis'&&['rows','columns'].indexOf(String(v))>=0)d.axis=String(v);
  afterChange();tcDraw();
}
function tcCustomOutlinePath(points){
  var d='';for(var i=0;i<points.length;i++)d+=(i?'L':'M')+(16+28*points[i][0]).toFixed(1)+' '+(36-32*points[i][1]).toFixed(1);
  return d+'Z';
}
function tcCustomHtml(){
  var d=tcCustomDef(),h='<p class="hint">Choose a tile shape, or build one from a face in your model. Stagger and interlock decide how the rows fit together.</p><div class="shape-choices" role="group" aria-label="Tile shape">';
  for(var i=0;i<TC_SHAPES.length;i++){
    var c=TC_SHAPES[i],on=c[0]===d.shape,path=c[0]==='polygon'&&d.points.length>=3?tcCustomOutlinePath(d.points):c[2];
    h+='<button type="button" class="edge-choice '+(on?'active':'')+'" data-segment-bind="custom_shape" data-segment-value="'+c[0]+'" aria-pressed="'+(on?'true':'false')+'"><svg viewBox="0 0 60 40" aria-hidden="true"><path d="'+path+'"/></svg><span>'+tcEsc(c[1])+'</span></button>';
  }
  h+='</div>';
  if(TC_SHAPE_ROUND_LABEL[d.shape])h+=tcRange('custom_round',TC_SHAPE_ROUND_LABEL[d.shape],0,100,'%',1);
  h+=tcRange('offset_ratio',d.axis==='columns'?'Column stagger':'Row stagger',0,100,'%',1);
  h+=tcRange('custom_nest','Interlock',0,100,'%',1);
  h+='<p class="hint">Interlock tucks each row into the one below, as close as the grout gap allows. Rounded and pointed ends nest; flat ends cannot.</p>';
  h+=tcSegment('custom_axis','Stagger',[['rows','Rows shift'],['columns','Columns shift']]);
  if(['arch','pointed','polygon'].indexOf(d.shape)>=0)h+=tcSegment('custom_facing','Facing',[['up','Same'],['alternate','Alternate'],['down','Flipped']]);
  h+='<div class="row"><span>Shape from a model face</span>'+tcAction('Use selected face','custom-capture')+'</div>';
  return h;
}
function tcDrawCustom(g,state,fill){
  var d=tcCustomDef(),tw=Math.max(state.tile_w||76,1),th=Math.max(state.tile_h||305,1),scale=Math.max(70/Math.max(tw,th),6/Math.min(tw,th));
  var grout=Math.max(state.grout||0,1.6/scale),stagger=Math.max(0,Math.min(1,(state.stagger||0)/100));
  g.save();g.scale(scale,scale);
  TcCustomTile.cells(d,-tw,-th,420/scale+tw,290/scale+th,tw,th,grout,stagger,function(poly,col,row){
    g.fillStyle=fill(col,row);g.beginPath();
    for(var i=0;i<poly.length;i++){if(i)g.lineTo(poly[i][0],poly[i][1]);else g.moveTo(poly[i][0],poly[i][1]);}
    g.closePath();g.fill();
  });
  g.restore();
}
function tcLayoutHtml(){
  if(S.mode==='panel'||S.mode==='terrain')return tcLegacyLayoutHtml();
  var m=S.mode,u=tcUnit(),layout=m==='tile'?S.layout:'',h='';
  if(m==='stone')h=tcRowNumber('stone_scale_mm','Average stone size',u,50*(S.mmFactor||1),600*(S.mmFactor||1),'any');
  else h='<div class="input-grid">'+tcNumber('tile_w',tcIsCurb()?'Unit length':layout==='tile_flemish'?'Stretcher length':layout==='tile_versailles'?'Base module':layout==='tile_wood_plank'?'Board length':'Width',u,1,null,'any')+(layout==='tile_versailles'?'':tcNumber('tile_h',tcIsCurb()?'Curb width':layout==='tile_flemish'?'Course height':layout==='tile_wood_plank'?'Board width':layout==='tile_custom'?'Height':m==='roof'?'Tile length':'Length',u,1,null,'any'))+'</div>';
  if(m==='tile'&&S.layout==='tile_custom')h+=tcCustomHtml();
  else if(m==='tile'){
    if(['grid','diagonal','herringbone','herringbone90','basketweave'].indexOf(S.layout)>=0){var f=S.mmFactor||1,sizes=S.unitCode===0||S.unitCode===1?[[304.8,304.8],[609.6,609.6],[609.6,304.8]]:[[300,300],[600,600],[600,300]];h+='<div class="quick-sizes">';for(var si=0;si<sizes.length;si++){var w=+(sizes[si][0]*f).toFixed(3),l=+(sizes[si][1]*f).toFixed(3);h+='<button type="button" class="chip" data-size-w="'+w+'" data-size-h="'+l+'">'+w+' × '+l+'</button>';}h+='</div>';}
    if(S.layout==='grid'||S.layout==='tile_wood_plank')h+=tcRange('offset_ratio','Bond stagger',0,100,'%',1);
    if(['tile_versailles','tile_flemish'].indexOf(S.layout)<0)h+=tcSegment('orientation','Direction',[['h','Horizontal'],['v','Vertical']]);
    h+=tcDetail('Fine alignment','Offsets and secondary stagger','<div class="input-grid">'+tcNumber('offset_x','Offset X',u,0,null,'any')+tcNumber('offset_y','Offset Y',u,0,null,'any')+'</div>'+tcRange('offset_ratio_y','Secondary stagger',0,100,'%',1),false);
  }
  if(m==='road'&&!tcIsCurb())h+=tcDetail('Alignment','Grid phase','<div class="input-grid">'+tcNumber('offset_x','Offset X',u,0,null,'any')+tcNumber('offset_y','Offset Y',u,0,null,'any')+'</div>',false);
  if(tcIsCurb())h+=tcSegment('curb_side','Side of path',[['internal','Internal'],['external','External']]);
  if(m==='roof')h+='<p class="hint">The selected roof profile determines course overlap. Eave projection is in Construction.</p>';
  return tcInspectorSection('Dimensions & placement','layout',h);
}
function tcDetailsHtml(){
  if(S.mode==='terrain')return tcLegacyDetailsHtml();
  if(S.mode==='panel')return tcSection('Construction')+tcRowNumber('panel_projection','Projection',tcUnit(),1,null,'any')+tcLegacyDetailsHtml()+tcSection('Joints & backing')+(S.panelType==='panel_slat'?tcRowNumber('panel_gap','Clear gap',tcUnit(),0,null,'any'):S.panelType==='panel_shiplap'?tcRowNumber('panel_reveal','Reveal gap',tcUnit(),0,null,'any'):'')+tcColorRow('grout_color','Backing color');
  var m=S.mode,roof=m==='roof',curb=tcIsCurb(),wood=S.layout==='tile_wood_plank',stone=m==='stone',h='';
  h+=tcInspectorSection(curb?'Curb dimensions':'Thickness','thickness',tcRowNumber('depth',curb?'Curb height':wood?'Board thickness':roof?'Profile depth':'Thickness',tcUnit(),1,null,'any')+(roof?tcRowNumber('roof_overhang','Eave projection',tcUnit(),0,null,'any'):''));
  if(curb)h+=tcInspectorSection('Cross-section','edges',tcSelect('curb_profile','Profile',tcCurbProfiles())+tcRowNumber('corner_r','Top arris','mm',0,100,.5)+(['curb_half_battered','curb_mountable'].indexOf(S.curbProfile)>=0?tcRowNumber('curb_batter','Face batter',tcUnit(),0,null,'any'):'')+tcToggle('curb_flip','Flip road face'));
  else if(!roof)h+=tcInspectorSection('Edges','edges',tcEdgeChoices()+tcDetail('Boundary treatment','Trim and overhang',tcToggle('edge_trim','Metal trim on selected edges')+'<p class="hint">Select boundary edges in SketchUp for trim or overhang.</p>',false));
  if(roof)h+=tcInspectorSection('Edges','edges',tcEdgeChoices()+tcDetail('Boundary treatment','Trim and overhang',tcToggle('edge_trim','Metal trim on selected edges')+'<p class="hint">Select boundary edges in SketchUp to place trim or overhang.</p>',false));
  h+=tcJointsHtml();
  if(!curb)h+=tcInspectorSection('Surface variation','variation',tcRange('relief',roof?'Weathering':stone?'Surface unevenness':wood?'Board variation':'Surface unevenness',0,100,'%',1)+(!roof?tcRange('stone_round',stone?'Corner wear':'Corner easing',0,100,'%',1):'')+(stone?tcRange('stone_jitter','Size variation',0,100,'%',1):'')+(roof?tcDetail('Footprint detail','Corner easing',tcRange('stone_round','Corner easing',0,100,'%',1),false):''));
  if(!curb&&S.layout==='tile_flemish')h+='<div class="row">'+tcToggle('flemish_accent','Accent headers')+'</div>';
  h+=tcDetail('Variation seed','Repeatable arrangement',tcRowNumber('seed','Seed','',0,null,1)+tcAction('Reshuffle','reshuffle'),false);
  return h;
}
function tcUpdateModified(){
  var values=tcRecommendedBindings(),sections=root.querySelectorAll('[data-setting-section]'),recess=tc$('tc-f-joint_recess');
  if(recess){
    var metrics=tcJointMetrics();
    recess.setAttribute('min',metrics.min);
    recess.setAttribute('max',metrics.max);
    if(!recess.hasAttribute('data-native-length')&&document.activeElement!==recess)recess.value=tcRecessValue();
  }
  for(var i=0;i<sections.length;i++){var section=sections[i],keys=tcSectionKeys(section.getAttribute('data-setting-section')),changed=false;
    for(var j=0;j<keys.length;j++){var key=keys[j],v=values[key];if(v==null)continue;var different=tcSettingDifferent(key,v);changed=changed||different;
      var input=tc$('tc-f-'+key);if(input&&section.contains(input)){input.classList.toggle('field-modified',different);input.setAttribute('title',different?'Modified from recommended '+v:'Recommended value');}}
    var badge=section.querySelector('.section-state');if(badge){badge.textContent=changed?'Modified':'Recommended';badge.classList.toggle('modified',changed);}
  }
}
function tcDrawSection(){
  var host=tc$('section-sample');if(!host)return;
  var curb=tcIsCurb(),roof=S.mode==='roof',shape='',edge=tcBindValue('edge'),focus=tcSectionFocus,active=function(key){return focus===key?' section-active':'';};
  if(curb)shape=S.curbProfile==='curb_square'?'M45 98V38H194V98Z':S.curbProfile==='curb_bullnose'?'M45 98V38H166Q194 38 194 65V98Z':S.curbProfile==='curb_mountable'?'M45 98V38H105Q150 38 194 86V98Z':'M45 98V38H150L194 80V98Z';
  else if(roof)shape='M35 94Q61 40 87 94Q113 108 139 94Q165 40 191 94L191 101Q165 47 139 101Q113 115 87 101Q61 47 35 101Z';
  else shape=edge==='crisp'?'M28 48H133V98H28Z M155 48H260V98H155Z':edge==='chamfer'?'M28 57L37 48H124L133 57V98H28Z M155 57L164 48H251L260 57V98H155Z':'M28 61Q28 48 41 48H120Q133 48 133 61V98H28Z M155 61Q155 48 168 48H247Q260 48 260 61V98H155Z';
  if(roof){var type=S.roofType||S.layout;if(['tile_corrugated','tile_roman','tile_concrete','tile_metal_tile','tile_barrel'].indexOf(type)<0)shape=type==='tile_standing_seam'?'M35 96H88V57H94V96H180V57H186V96H245V101H35Z':type==='tile_solar'?'M35 78H245V96H35Z':'M35 86L235 72V81L35 99Z';}
  var depth=tcNum('depth',10),recess=tcRecessValue(),fillY=48+Math.min(50,50*recess/Math.max(depth,.001));
  host.innerHTML='<svg viewBox="0 0 300 140" role="img" aria-label="Illustrative '+(roof?'roof covering':curb?'curb':'tile and joint')+' section. Not to scale."><path class="section-stock'+active('corner_r')+'" d="'+shape+'"/>'+(!curb&&!roof&&tcBindValue('joint')!=='open'?'<path class="section-joint'+active('joint_recess')+active('grout')+'" d="M133 '+fillY+'H155V98H133Z"/>':'')+(curb||roof?'<path class="section-dimension'+active(curb?'tile_h':'tile_w')+'" d="M45 24H194M45 19V29M194 19V29"/><text x="120" y="14" text-anchor="middle">'+tcEsc(tcNum(curb?'tile_h':'tile_w',0)+' '+tcUnit())+' width</text>':'')+'<path class="section-dimension'+active('depth')+'" d="M276 48V98M271 48H281M271 98H281"/><text x="267" y="128" text-anchor="end">'+tcEsc(depth+' '+tcUnit())+' '+(curb?'height':roof?'profile depth':'thickness')+'</text>'+(!roof&&!curb?'<path class="section-dimension'+active('grout')+'" d="M133 30H155M133 25V35M155 25V35"/><text x="144" y="18" text-anchor="middle">'+tcEsc(tcNum('grout',0)+' '+tcUnit())+' joint</text>':'')+'</svg><p class="sample-caption">'+(roof?'Profile concept · use SketchUp preview for the selected roof geometry':'Section schematic · not to scale')+'</p>';
}
function tcSampleSync(){
  var canvas=tc$('surface'),section=tc$('section-sample'),label=tc$('preview-label');if(!section)return;
  var supported=S.mode!=='terrain'&&S.mode!=='panel',sectionView=tcSampleView==='section'&&supported;
  canvas.hidden=sectionView;section.hidden=!sectionView;label.hidden=sectionView;tc$('rotate-preview').hidden=sectionView;
  var buttons=root.querySelectorAll('[data-sample-view]');for(var i=0;i<buttons.length;i++){var b=buttons[i],v=b.getAttribute('data-sample-view');b.disabled=v==='section'&&!supported;b.setAttribute('aria-pressed',String(v===(sectionView?'section':'layout')));}
  tcDrawSection();
}
function tcInspectorInstall(){
  var tabs=tcApp.querySelector('.tabs'),construction=tc$('tab-details'),finish=tc$('tab-material');construction.textContent='Construction';finish.textContent='Finish';tabs.insertBefore(construction,finish);
  var preview=tcApp.querySelector('.preview-region'),bar=document.createElement('div');bar.className='sample-toolbar';bar.innerHTML='<span>Illustration</span><div role="group" aria-label="Illustration view"><button type="button" data-sample-view="layout" aria-pressed="false">Layout</button><button type="button" data-sample-view="section" aria-pressed="true">Section</button></div>';preview.insertBefore(bar,preview.firstChild);
  var section=document.createElement('div');section.id='section-sample';preview.querySelector('.preview-top').appendChild(section);preview.hidden=false;var pattern=tc$('pattern-disclosure');if(pattern)pattern.parentNode.insertBefore(preview,pattern.nextSibling);
  root.addEventListener('click',function(e){var b=e.target.closest&&e.target.closest('[data-sample-view]');if(b){tcSampleView=b.getAttribute('data-sample-view');tcSampleSync();tcDraw();}});
  root.addEventListener('focusin',function(e){tcSectionFocus=e.target.getAttribute('data-bind')||e.target.getAttribute('data-range-bind')||'';tcDrawSection();});
}

function tcRenderSettings(){
  var p=tc$('settings-panel');if(!p)return;
  var scroll=p.scrollTop,active=document.activeElement,focusId=active&&p.contains(active)?active.id:null;
  var memory=tcRenderSettings._details||(tcRenderSettings._details={}),previous=tcRenderSettings._key;
  function detailName(el){var s=el.querySelector('summary');return s&&s.firstChild?String(s.firstChild.textContent||'').trim():'';}
  if(previous){var saved={},old=p.querySelectorAll('details');for(var i=0;i<old.length;i++)saved[detailName(old[i])]=old[i].open;memory[previous]=saved;}
  var key=(S.mode||'tile')+'|'+(tcCurrentProfile().id||'')+'|'+tcTab;
  p.innerHTML=tcTab==='layout'?tcLayoutHtml():tcTab==='material'?tcMaterialHtml():tcDetailsHtml();
  tcRenderSettings._key=key;
  if(memory[key]){var list=p.querySelectorAll('details');for(var j=0;j<list.length;j++){var name=detailName(list[j]);if(Object.prototype.hasOwnProperty.call(memory[key],name))list[j].open=memory[key][name];}}
  var scope=tcCompactScope(),rendered=p.querySelectorAll('input[data-bind]'),renderedBinds={};
  for(var ri=0;ri<rendered.length;ri++){var renderedBind=rendered[ri].getAttribute('data-bind');renderedBinds[renderedBind]=true;var savedEntry=tcInvalidCompactFields[scope+'|'+renderedBind];if(savedEntry){rendered[ri].value=savedEntry.raw;rendered[ri].setAttribute('aria-invalid','true');}}
  // A conditional field can disappear when its controlling setting changes
  // (for example Wainscot height after Full-wall is enabled, or Terrain patch
  // size after a face is selected). Do not allow that obsolete error to keep the
  // whole profile blocked after the field is no longer applicable.
  for(var staleKey in tcInvalidCompactFields)if(Object.prototype.hasOwnProperty.call(tcInvalidCompactFields,staleKey)&&staleKey.indexOf(scope+'|')===0){var stale=tcInvalidCompactFields[staleKey];if(stale&&!tcCompactFieldRelevant(stale.bind)||(stale&&stale.tab===tcTab&&!renderedBinds[stale.bind]))delete tcInvalidCompactFields[staleKey];}
  p.scrollTop=scroll;
  var next=focusId&&tc$(focusId);if(next&&p.contains(next)){try{next.focus({preventScroll:true});}catch(ignore){next.focus();}p.scrollTop=scroll;}
  tcSyncButtons();tcUpdateModified();tcSampleSync();tcFormatVisibleLengths();
}
function tcSetColor(type,hex){
  var rgb=h2r(hex||'');if(!rgb)return;
  if(type==='terrain'){S.terrain_rgb=rgb.slice();afterChange();return;}
  if(type==='tile'||type==='tile2'||type==='tile3')setColor(type,rgb);
  else if(type==='grout_color')setColor('grout',rgb);
}
function tcCompactScope(){var state=window.S||{},mode=state.mode||'tile',profile='';if(mode==='stone')profile=state.stoneType||'';else if(mode==='terrain')profile=state.terrainType||'';else if(mode==='panel')profile=state.panelType||'';else if(mode==='roof')profile=state.roofType||'';else profile=state.layout||'';return mode+'|'+profile;}
function tcCompactFieldRelevant(bind){var state=window.S||{},mode=state.mode||'tile';if(bind==='joint_recess')return ['tile','stone','road'].indexOf(mode)>=0&&state.layout!=='tile_curb'&&tcBindValue('joint')==='grout'&&tcNum('grout',0)>0;if(bind==='terrain_size')return mode==='terrain'&&(state.faceCount||0)<=0;if(bind==='panel_wainscot_h')return mode==='panel'&&state.panelType!=='panel_wave'&&!tcBool('panel_fullwall',true);if(bind==='curb_batter')return mode==='road'&&state.layout==='tile_curb'&&['curb_half_battered','curb_mountable'].indexOf(state.curbProfile||'curb_half_battered')>=0;if(bind==='tex_span_w'||bind==='tex_span_h')return (mode==='tile'||mode==='stone')&&!!state.tileTexName&&(state.color_scheme||'original')==='single'&&tcBool('tex_span',false);if(bind==='tile_h'&&mode==='tile'&&state.layout==='tile_versailles')return false;return true;}
function tcCompactKey(bind){return tcCompactScope()+'|'+bind;}
function tcRememberCompactError(target){var bind=target&&target.getAttribute?target.getAttribute('data-bind'):null;if(!bind)return;tcInvalidCompactFields[tcCompactKey(bind)]={bind:bind,raw:String(target.value==null?'':target.value),label:target.getAttribute('aria-label')||bind,tab:tcTab};}
function tcForgetCompactError(bind){if(bind)delete tcInvalidCompactFields[tcCompactKey(bind)];}
function tcSetBinding(bind,value,kind){
  var v=value;
  function sync(){
    var value=tcBindValue(bind),slider=tc$('tc-r-'+bind),box=tc$('tc-f-'+bind);
    if(slider)slider.value=value;
    if(box&&kind!=='number'){
      if(S.nativeLengths&&tcIsLength(bind))tcFormatVisibleLengths();
      else box.value=value;
    }
  }
  if(kind==='checkbox')v=!!value;
  if(bind.indexOf('custom_')===0){tcSetCustom(bind.slice(7),v);sync();return;}
  if(bind==='color'||bind==='color2'||bind==='color3'||bind==='terrain'||bind==='grout_color'){
    tcSetColor(bind,v);return;
  }
  if(bind==='joint_recess'){
    var metrics=tcJointMetrics(),recess=Math.max(metrics.min,Math.min(metrics.max,Number(v)));
    var fill=metrics.depth>0?Math.round(100*(1-recess/metrics.factor/metrics.depth)/metrics.mult):0;
    if(Math.abs(recess-metrics.min)<=.000051)fill=95;
    var joint=tcLegacy('grout_fill');joint.value=Math.max(1,Math.min(95,fill));tcDispatch(joint,'input');
    if(kind==='number-commit'){var field=tc$('tc-f-joint_recess');if(field)field.value=tcRecessValue();}tcSampleSync();return;
  }
  if(bind==='scheme'){setScheme(String(v));tcRenderSettings();tcDraw();return;}
  if(bind==='offset_ratio'){S.offset_ratio=Math.max(0,Math.min(1,Number(v)/100));setBondSliders(S.offset_ratio,S.offset_ratio_y);afterChange();sync();return;}
  if(bind==='offset_ratio_y'){S.offset_ratio_y=Math.max(0,Math.min(1,Number(v)/100));setBondSliders(S.offset_ratio,S.offset_ratio_y);afterChange();sync();return;}
  if(bind==='joint'){setJointType(String(v));tcRenderSettings();return;}
  if(bind==='edge'){setEdgeProfile(String(v));tcRenderSettings();return;}
  if(bind==='panel_edge'){var bevel=tcLegacy('panel_bevel'),rounded=tcLegacy('panel_round');if(bevel&&rounded){if(v==='crisp'){bevel.value=0;rounded.checked=false;}else{if(Number(bevel.value)<=0)bevel.value=v==='bullnose'?2:1;rounded.checked=v==='bullnose';}onPanelBevel();}tcRenderSettings();return;}
  if(bind==='orientation'){
    if(S.layout==='tile_versailles'||S.layout==='tile_flemish'){tcRenderSettings();return;}
    setOrient(String(v));tcRenderSettings();return;
  }
  if(bind==='panel_orient'){setPanelOrient(String(v));tcRenderSettings();return;}
  if(bind==='curb_side'){setCurbSide(String(v));tcRenderSettings();return;}
  if(bind==='curb_profile'){
    var wanted=String(v),choices=document.querySelectorAll('#curb_grid .pat-btn'),cb=null;
    for(var ci=0;ci<choices.length;ci++){if(choices[ci].getAttribute('data-curb')===wanted){cb=choices[ci];break;}}
    var finish=tcCaptureFinish();if(cb)selectCurb(cb);tcRestoreFinish(finish);afterChange();tcRenderSettings();tcDraw();return;
  }
  if(bind==='seed'){var se=tcLegacy('shape_seed');if(se){se.value=Math.max(0,parseInt(v,10)||0);onSeedEdit();sync();}return;}
  if(bind==='stone_scale'){var ss=tcLegacy('stone_scale');if(ss){ss.value=Math.max(0,Math.min(100,Number(v)||0));onStoneSize();sync();}return;}
  if(bind==='stone_scale_mm'){var size=tcLegacy('stone_scale');if(size){size.step='any';size.value=Math.max(0,Math.min(100,((Number(v)/(S.mmFactor||1))-STONE_SIZE_MIN)/(STONE_SIZE_MAX-STONE_SIZE_MIN)*100));onStoneSize();sync();}return;}
  var el=tcLegacy(bind);if(!el)return;
  if(kind==='checkbox'){el.checked=!!v;tcDispatch(el,'change');return;}
  if(el.type==='range'||tc$('tc-r-'+bind)){
    if(S.nativeLengths&&tcIsLength(bind))el.step='any';
    var min=parseFloat(el.min),max=parseFloat(el.max),n=parseFloat(v);if(bind==='corner_r'&&tcIsCurb()){max=100;el.max='100';}if(bind==='shade_count')n=Math.floor(n);if(!isNaN(min))n=Math.max(min,n);if(!isNaN(max))n=Math.min(max,n);el.value=n;tcDispatch(el,'input');sync();return;
  }
  el.value=v;tcDispatch(el,'input');sync();
}
function tcSetRange(target){
  var bind=target.getAttribute('data-range-bind'),v=parseFloat(target.value);tcSetBinding(bind,v,'range');
}
function tcOpenOverlay(title,body,foot,count){
  if(tc$('overlay').hidden)tcOverlayOpener=document.activeElement;tc$('overlay-title').textContent=title;tc$('overlay-body').innerHTML=body;tc$('overlay-foot').innerHTML=foot||'';tc$('overlay-count').textContent=count||'';
  var overlay=tc$('overlay');overlay.setAttribute('role','dialog');overlay.setAttribute('aria-modal','true');overlay.setAttribute('aria-labelledby','overlay-title');overlay.hidden=false;
  var children=tcApp.children;for(var i=0;i<children.length;i++)if(children[i]!==overlay&&!children[i].contains(overlay)&&children[i].getAttribute('role')!=='status'){if(!children[i].hasAttribute('data-tc-modal-hidden'))children[i].setAttribute('data-tc-modal-hidden',children[i].getAttribute('aria-hidden')||'');children[i].setAttribute('aria-hidden','true');}
  // Put focus in the first useful field for each overlay. Presets should open ready for a name; pattern search keeps the same behavior.
  var search=overlay.querySelector('input[type="search"],input.search,input.preset-name');(search||tc$('overlay-back')).focus();
}
function tcCloseOverlay(){tc$('overlay').hidden=true;var hidden=root.querySelectorAll('[data-tc-modal-hidden]');for(var i=0;i<hidden.length;i++){var before=hidden[i].getAttribute('data-tc-modal-hidden');if(before)hidden[i].setAttribute('aria-hidden',before);else hidden[i].removeAttribute('aria-hidden');hidden[i].removeAttribute('data-tc-modal-hidden');}if(tcOverlayOpener&&tcOverlayOpener.focus)tcOverlayOpener.focus();tcOverlayOpener=null;}
function tcProfileChoiceSelected(p,current){
  return p.id===current.id&&((p.id!=='grid')||Math.abs(parseFloat(p.ratio)-parseFloat(current.ratio||0))<.01);
}
function tcPatternCardMarkup(p,current){
  var selected=tcProfileChoiceSelected(p,current);
  return '<button type="button" class="pattern-card" role="radio" aria-checked="'+(selected?'true':'false')+'" aria-pressed="'+(selected?'true':'false')+'" data-profile-choice="'+tcEsc(p.id)+'" data-profile-ratio="'+tcEsc(p.ratio)+'">'+p.svg+'<span>'+tcEsc(p.label)+'</span></button>';
}
function tcPatternChoicesMarkup(){
  var list=tcProfileRecords(S.mode),current=tcCurrentProfile(),h='<div class="pattern-count-row"><span class="pattern-count">'+list.length+' patterns</span></div><div class="pattern-grid" id="tc-pattern-grid" role="radiogroup" aria-label="'+tcEsc(tcModeNames[S.mode]||'Surface')+' patterns">';
  var matches=0;
  for(var i=0;i<list.length;i++){
    h+=tcPatternCardMarkup(list[i],current);matches++;
  }
  if(!matches)h+='<p class="hint pattern-empty" style="grid-column:1/-1">No patterns found.</p>';
  return h+'</div>';
}
function tcRenderPatternChoices(){
  var body=tc$('pattern-body');if(!body)return;
  body.innerHTML=tcPatternChoicesMarkup();
  body.setAttribute('data-mode',S.mode||'tile');
}
function tcSyncPatternDisclosure(){
  var disclosure=tc$('pattern-disclosure'),body=tc$('pattern-body');if(!disclosure||!body)return;
  var mode=S.mode||'tile',profile=tcCurrentProfile(),title=tc$('pattern-kind'),name=tc$('pattern-name'),icon=tc$('pattern-icon');
  if(title)title.textContent=(tcModeNames[mode]||'Surface')+' pattern';
  if(name)name.textContent=profile.label||'Pattern';
  if(icon)icon.innerHTML=profile.svg||'';
  if(body.getAttribute('data-mode')!==mode||!body.firstChild)tcRenderPatternChoices('');
  var cards=body.querySelectorAll('[data-profile-choice]');
  for(var i=0;i<cards.length;i++){
    var selected=cards[i].getAttribute('data-profile-choice')===profile.id&&((profile.id!=='grid')||Math.abs(parseFloat(cards[i].getAttribute('data-profile-ratio')||0)-parseFloat(profile.ratio||0))<.01);
    cards[i].setAttribute('aria-checked',selected?'true':'false');cards[i].setAttribute('aria-pressed',selected?'true':'false');
  }
}
function tcSyncSurfacePicker(){
  var grid=tc$('surface-type-grid'),cards=root.querySelectorAll('.surface-type-card,.mode-card'),mode=S.mode||'tile';
  if(grid&&!grid.hidden)grid.setAttribute('aria-label','Surface type. '+(tcModeNames[mode]||'Tiles')+' selected.');
  for(var i=0;i<cards.length;i++){
    var selected=cards[i].getAttribute('data-mode-choice')===mode;
    cards[i].classList.toggle('active',selected);cards[i].setAttribute('aria-checked',selected?'true':'false');cards[i].setAttribute('aria-pressed',selected?'true':'false');cards[i].setAttribute('aria-selected',selected?'true':'false');
    if(cards[i].classList.contains('surface-type-card'))cards[i].tabIndex=selected?0:-1;
  }
  tcSyncPatternDisclosure();
}
function tcInstallSurfaceChrome(){
  var modebar=tcApp.querySelector('.modebar'),modeButton=tc$('mode-open'),preview=tcApp.querySelector('.preview-region'),tabs=tcApp.querySelector('.tabs');
  if(modebar&&!tc$('surface-type-grid')){
    var label=document.createElement('span');label.className='mode-section-label';label.textContent='Surface type';modebar.insertBefore(label,modeButton||modebar.firstChild);
    var grid=document.createElement('div');grid.id='surface-type-grid';grid.className='surface-type-grid';grid.setAttribute('role','radiogroup');grid.setAttribute('aria-label','Surface type');
    for(var k in tcModeNames){
      if(!Object.prototype.hasOwnProperty.call(tcModeNames,k))continue;
      var card=document.createElement('button');card.type='button';card.className='surface-type-card';card.setAttribute('role','radio');card.setAttribute('data-mode-choice',k);card.innerHTML=tcModeIcons[k]+'<span>'+tcEsc(tcModeNames[k])+'</span>';grid.appendChild(card);
    }
    modebar.parentNode.insertBefore(grid,modebar.nextSibling);
  }
  if(modeButton){modeButton.hidden=true;modeButton.setAttribute('aria-haspopup','false');modeButton.setAttribute('aria-expanded','true');modeButton.setAttribute('title','Choose surface type');}
  if(preview&&!tc$('pattern-disclosure')){
    var old=tc$('pattern-open');if(old)old.parentNode.removeChild(old);
    var disclosure=document.createElement('details');disclosure.id='pattern-disclosure';disclosure.className='pattern-disclosure';
    disclosure.innerHTML='<summary id="pattern-open" class="pattern-summary"><span class="pattern-summary-icon" id="pattern-icon"></span><span class="pattern-summary-copy"><strong id="pattern-kind">Pattern</strong><small id="pattern-name">Square grid</small></span><span class="pattern-summary-action">Change</span></summary><div class="pattern-disclosure-body" id="pattern-body"></div>';
    preview.parentNode.insertBefore(disclosure,tabs||null);
  }
}
function tcModePicker(){
  var grid=tc$('surface-type-grid');
  if(grid){
    grid.hidden=false;
    var cards=grid.querySelectorAll('.surface-type-card'),mode=S.mode||'tile';
    for(var i=0;i<cards.length;i++)if(cards[i].getAttribute('data-mode-choice')===mode){cards[i].focus();break;}
    return;
  }
  var h='<p class="hint" style="margin-top:0;margin-bottom:15px">Choose what you want to create.</p><div class="mode-grid">';for(var k in tcModeNames){if(!Object.prototype.hasOwnProperty.call(tcModeNames,k))continue;var n=tcModeNames[k],count=tcProfileRecords(k).length;h+='<button type="button" class="mode-card '+(S.mode===k?'active':'')+'" data-mode-choice="'+k+'">'+tcModeIcons[k]+'<span><strong>'+tcEsc(n)+'</strong><small>'+count+' pattern'+(count===1?'':'s')+'</small></span></button>';}h+='</div>';tcOpenOverlay('Surface type',h,'Six surfaces. One familiar workspace.');
}
function tcPatternPicker(){
  var disclosure=tc$('pattern-disclosure');
  if(disclosure){
    disclosure.open=true;
    tcRenderPatternChoices();
    var choice=disclosure.querySelector('[aria-checked="true"]')||disclosure.querySelector('[data-profile-choice]');if(choice)choice.focus();
    return;
  }
  var list=tcProfileRecords(S.mode),h='<div class="pattern-grid" id="tc-pattern-grid">';for(var i=0;i<list.length;i++)h+=tcPatternCardMarkup(list[i],tcCurrentProfile());h+='</div>';tcOpenOverlay(tcModeNames[S.mode]+' patterns',h,'Dimensions stay editable after choosing a pattern.',String(list.length)+' patterns');
}
function tcPresetNames(){var e=tcLegacy('preset_select'),a=[];if(e)for(var i=0;i<e.options.length;i++)if(e.options[i].value)a.push(e.options[i].value);return a;}
function tcPresetPicker(){
  if(!tcPresetPicker.listening){
    document.addEventListener('tc-presets-updated',function(event){
      if(tc$('overlay').hidden||tc$('overlay-title').textContent!=='Saved presets')return;
      var input=tc$('preset-name'),keep=event.detail&&event.detail.savedName?'':input?input.value:'';
      tcPresetPicker();tc$('preset-name').value=keep;
    });
    tcPresetPicker.listening=true;
  }
  var names=tcPresetNames(),metadata=S.presetMetadata||{},h='<div class="save-row"><input class="preset-name" id="preset-name" aria-label="Preset name" placeholder="Name this setup…" maxlength="60"><button type="button" class="secondary" data-action="save-preset" style="padding:6px 9px;min-height:32px">Save</button></div><p class="hint">Save a complete setup, including its material.</p><div>';
  for(var i=0;i<names.length;i++){
    var p=metadata[names[i]],summary=p?(tcModeNames[p.mode]||'Tiles')+' · '+p.tile_w+' × '+p.tile_h+' '+p.unit:'Saved setup';
    h+='<div class="preset-item"><button type="button" data-load-preset="'+tcEsc(names[i])+'"><strong>'+tcEsc(names[i])+'</strong><small>'+tcEsc(summary)+'</small></button><button type="button" class="icon-btn" data-delete-preset="'+tcEsc(names[i])+'" aria-label="Delete '+tcEsc(names[i])+'">×</button></div>';
  }
  if(!names.length)h+='<p class="hint" style="padding:20px 0;text-align:center">Your saved setups will appear here.</p>';
  h+='</div>';tcOpenOverlay('Saved presets',h,'Presets are saved in SketchUp.');
}
function tcSettingsPicker(){tcOpenOverlay('Settings',tcSettingsBody(),'Appearance and keyboard shortcuts.');}
function tcEnsureSettingsButton(){
  if(tc$('settings-open'))return;
  var actions=tcApp&&tcApp.querySelector('.title-actions');if(!actions)return;
  var button=document.createElement('button');button.type='button';button.className='icon-btn';button.id='settings-open';button.title='Settings';button.setAttribute('aria-label','Settings');button.setAttribute('aria-haspopup','dialog');
  button.innerHTML='<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M9.671 4.136a2.34 2.34 0 0 1 4.659 0 2.34 2.34 0 0 0 3.319 1.915 2.34 2.34 0 0 1 2.33 4.033 2.34 2.34 0 0 0 0 3.831 2.34 2.34 0 0 1-2.33 4.033 2.34 2.34 0 0 0-3.319 1.915 2.34 2.34 0 0 1-4.659 0 2.34 2.34 0 0 0-3.32-1.915 2.34 2.34 0 0 1-2.33-4.033 2.34 2.34 0 0 0 0-3.831A2.34 2.34 0 0 1 6.35 6.051a2.34 2.34 0 0 0 3.319-1.915"/><circle cx="12" cy="12" r="3"/></svg>';
  actions.insertBefore(button,tc$('collapse')||actions.firstChild);
}
function tcResetFinishColors(){
  var c=S.mode==='panel'?(PANEL_PROFILE_COLORS[S.panelType]||{}):S.mode==='terrain'?(TERRAIN_PROFILE_DEFAULTS[S.terrainType]||{}):tcIsCurb()?(CURB_PROFILE_COLORS[S.curbProfile]||{}):tcProfileDefaults();
  var grout=S.grout_rgb.slice();
  if(S.mode==='terrain'){S.terrain_rgb=c.rgb.slice();}
  else{applyProfileColors({rgb:c.rgb,rgb2:c.rgb2,rgb3:c.rgb3,scheme:S.tileTexName?'single':(c.scheme||'single'),shades:c.shades||3});S.grout_rgb=grout;}
  afterChange();tcRefresh(true);tcSyncToast('Recommended finish colors restored');
}
function tcCaptureFinish(){
  var state={},fields={},keys=['tile_rgb','tile2_rgb','tile3_rgb','grout_rgb','terrain_rgb','color_scheme','tileTexName','tileTexUrl'];
  for(var i=0;i<keys.length;i++){var v=S[keys[i]];state[keys[i]]=Array.isArray(v)?v.slice():v;}
  var ids=['shade_count','tex_span','randomize_texture','tex_span_w','tex_span_h'];for(var j=0;j<ids.length;j++){var el=tcLegacy(ids[j]);if(el)fields[ids[j]]={value:el.value,checked:el.checked};}
  return {state:state,fields:fields};
}
function tcRestoreFinish(snapshot){
  for(var key in snapshot.state)if(Object.prototype.hasOwnProperty.call(snapshot.state,key))S[key]=snapshot.state[key];
  for(var id in snapshot.fields)if(Object.prototype.hasOwnProperty.call(snapshot.fields,id)){var el=tcLegacy(id);if(el){el.value=snapshot.fields[id].value;el.checked=snapshot.fields[id].checked;}}
  refreshColor('tile');refreshColor('tile2');refreshColor('tile3');refreshColor('grout');updateSchemeUI();
}
function tcChooseProfile(id,ratio){
  var b=null,mode=S.mode,selector=mode==='tile'?'#pattern_card .pat-btn':mode==='stone'?'#stone_grid .pat-btn':mode==='terrain'?'#terrain_grid .pat-btn':mode==='panel'?'#panel_grid .pat-btn':mode==='roof'?'#roof_card .pat-btn':(tc$('#road_mode_grid')?'#road_mode_grid .pat-btn':'#road_card .pat-btn');var nodes=document.querySelectorAll(selector);for(var i=0;i<nodes.length;i++){var n=nodes[i],nid=n.getAttribute('data-layout')||n.getAttribute('data-stone')||n.getAttribute('data-terrain')||n.getAttribute('data-panel')||n.getAttribute('data-roof')||n.getAttribute('data-curb');if(nid===id&&((id!=='grid')||Math.abs(parseFloat(n.getAttribute('data-ratio')||0)-parseFloat(ratio||0))<.01)){b=n;break;}}
  if(b){if(mode==='tile')selectPat(b);else if(mode==='stone')selectStone(b);else if(mode==='terrain')selectTerrain(b);else if(mode==='panel')selectPanel(b);else if(mode==='roof')selectRoof(b);else if(id==='tile_curb'||id==='tile_jointed')selectPat(b);}updateSchemeUI();afterChange();tcCloseOverlay();tcRefresh(true);
}
/* Keyboard shortcuts work from the preview and from any non-editing part of the
   compact panel. Text fields, selects, tabs, and radio-style choices keep their
   native/navigation behavior. The same legacy callbacks are used as mouse/bridge
   edits, so an active SketchUp live preview receives each change immediately. */
var tcPreviewModes=['tile','stone','panel','terrain','road','roof'];
function tcPreviewFocus(){
  var canvas=tc$('surface');if(!canvas)return;
  canvas.tabIndex=0;
  canvas.setAttribute('aria-keyshortcuts','ArrowLeft ArrowRight ArrowUp ArrowDown Shift+ArrowLeft Shift+ArrowRight Shift+ArrowUp Shift+ArrowDown R Space Enter');
  canvas.removeAttribute('title');
}
function tcCycleMode(direction){
  var index=tcPreviewModes.indexOf(S.mode||'tile');if(index<0)index=0;
  var next=tcPreviewModes[(index+direction+tcPreviewModes.length)%tcPreviewModes.length];
  tcSetMode(next);tcSyncToast('Surface style: '+tcModeNames[next]);
}
function tcCycleLayout(direction){
  var list=tcProfileRecords(S.mode),current=tcCurrentProfile(),index=-1,i;
  for(i=0;i<list.length;i++){
    if(list[i].id===current.id&& (list[i].id!=='grid'||Math.abs(parseFloat(list[i].ratio||0)-parseFloat(current.ratio||0))<.01)){index=i;break;}
  }
  if(index<0)index=direction>0?-1:list.length;
  var next=list[(index+direction+list.length)%list.length];if(!next)return;
  tcChooseProfile(next.id,next.ratio);tcSyncToast('Layout: '+(next.label||next.id));
}
function tcNudgeAlignment(dx,dy){
  var step=.05,changed=false;
  if(S.mode==='tile'&&(S.layout==='grid'||S.layout==='tile_wood_plank')){
    if(dx){tcSetBinding('offset_ratio',Math.round(Math.max(0,Math.min(1,(S.offset_ratio||0)+dx*step))*100),'range');changed=true;}
    if(dy&&S.layout==='grid'){tcSetBinding('offset_ratio_y',Math.round(Math.max(0,Math.min(1,(S.offset_ratio_y||0)+dy*step))*100),'range');changed=true;}
  }
  if(changed)tcSyncToast('Alignment: '+Math.round((S.offset_ratio||0)*100)+'% × '+Math.round((S.offset_ratio_y||0)*100)+'%');
  else tcSyncToast('Alignment arrows are available on grid layouts.');
}
function tcHandlePreviewShortcut(event){
  var key=event.key,handled=true;
  if(key==='ArrowLeft'||key==='ArrowRight'){
    if(event.shiftKey)tcNudgeAlignment(key==='ArrowLeft'?-1:1,0);else tcCycleLayout(key==='ArrowLeft'?-1:1);
  }else if(key==='ArrowUp'||key==='ArrowDown'){
    if(event.shiftKey)tcNudgeAlignment(0,key==='ArrowUp'?1:-1);else tcCycleMode(key==='ArrowUp'?-1:1);
  }else if((key==='r'||key==='R')&&!tcApp.querySelector('.preview-region').hidden){tcRotation=(tcRotation+90)%360;tcDraw();tcSyncToast('Preview rotated '+tcRotation+'°');}
  else if(key===' '||key==='Spacebar'){if(!tc$('preview').disabled)tc$('preview').click();}
  else if(key==='Enter'){tcPatternPicker();}
  else handled=false;
  if(handled){event.preventDefault();event.stopPropagation();}
}
function tcPreviewKeydown(event){
  var canvas=tc$('surface');if(!canvas||event.target!==canvas||!tc$('overlay').hidden)return;
  tcHandlePreviewShortcut(event);
}
function tcGlobalShortcutKeydown(event){
  var overlay=tc$('overlay');if(!overlay||!overlay.hidden||event.defaultPrevented)return;
  var target=event.target,tag=target&&target.tagName?String(target.tagName).toUpperCase():'';
  if(tag==='INPUT'||tag==='TEXTAREA'||tag==='SELECT'||(target&&target.isContentEditable))return;
  if(target&&target.closest&&target.closest('.tab,[role="radio"],summary'))return;
  // Arrow keys on a focused action button belong to that control; they must
  // not cycle the inspector mode/layout underneath it.
  if(target&&target.closest&&target.closest('button,a,summary'))return;
  if(target&&target.closest&&target.closest('[role="button"]'))return;
  if(target&&target!==document&&target!==document.body&&target!==document.documentElement&&!root.contains(target))return;
  tcHandlePreviewShortcut(event);
}
function tcSetMode(mode){if(typeof setMode==='function')setMode(mode);tcCloseOverlay();var layoutTab=tc$('tab-layout');if(layoutTab)layoutTab.click();tcRefresh(true);}
function tcSyncSelection(){
  var el=tc$('selection'),lab=tc$('selection-label'),area=tc$('selection-area'),warn=false,n=S.faceCount||0,e=S.edgeCount||0;
  if(tcIsCurb()){if(e>0){lab.textContent=e+' edge'+(e===1?'':'s')+' selected';area.textContent='';}else{lab.textContent='Select an edge or curve';area.textContent='';warn=true;}}
  else if(S.mode==='terrain'&&n<=0){lab.textContent='Standalone terrain patch';area.textContent='';}
  else if(n>0){lab.textContent=S.generated?'Editing selected surface':n+' face'+(n===1?'':'s')+' selected';area.textContent=S.faceArea?((Math.round((S.faceArea*0.00064516)*10)/10)+' m²'):'';}
  else{lab.textContent='Select faces in SketchUp to generate';area.textContent='';warn=true;}
  el.classList.toggle('warn',warn);
}
function tcSyncHeader(){
  var mode=S.mode||'tile',p=tcCurrentProfile(),mi=tc$('mode-icon');if(mi)mi.innerHTML=tcModeIcons[mode]||'';tc$('mode-name').textContent=tcModeNames[mode]||'Tiles';var patternName=tc$('pattern-name');if(patternName)patternName.textContent=p.label||'Pattern';tc$('preview-label').textContent='Pattern sample';
  tc$('surface').setAttribute('aria-label','Pattern sample. Illustrative; live preview appears in SketchUp.');
}
function tcCompactInputErrors(){
  var state=window.S||{},mode=state.mode||'tile',profile=mode==='stone'?(state.stoneType||''):mode==='terrain'?(state.terrainType||''):mode==='panel'?(state.panelType||''):mode==='roof'?(state.roofType||''):(state.layout||''),errors=[],seen={},present={},currentTab=typeof tcTab==='string'?tcTab:'',scope=mode+'|'+profile,fields=root.querySelectorAll('input[data-bind]');
  function add(bind,label){var key=scope+'|'+bind;if(seen[key])return;seen[key]=true;errors.push({id:bind,message:(label||bind)+' must be a valid number.'});}
  for(var i=0;i<fields.length;i++){
    var field=fields[i],raw=String(field.value==null?'':field.value).trim();
    if(field.getAttribute('data-native-length')?raw!==field.getAttribute('data-length-valid'):(raw===''||!isFinite(Number(raw))||(field.validity&&!field.validity.valid))){
      var bind=field.getAttribute('data-bind')||field.id,label=field.getAttribute('aria-label')||bind;
      present[bind]=true;add(bind,label);
    }
  }
  if(typeof tcInvalidCompactFields==='object'&&tcInvalidCompactFields)for(var savedKey in tcInvalidCompactFields)if(Object.prototype.hasOwnProperty.call(tcInvalidCompactFields,savedKey)&&savedKey.indexOf(scope+'|')===0){var saved=tcInvalidCompactFields[savedKey];if(!saved||!tcCompactFieldRelevant(saved.bind)){delete tcInvalidCompactFields[savedKey];continue;}if(saved.tab===currentTab&&!present[saved.bind])continue;add(saved.bind,saved.label);}
  return errors;
}
// The legacy debounce calls this through window so it can reject a queued
// preview when the compact field is midway through an edit.
window.tcCompactInputErrors=tcCompactInputErrors;
function tcShowCompactInputErrors(){
  var errors=tcCompactInputErrors();
  if(errors.length&&typeof window.showValidationErrors==='function')window.showValidationErrors(errors);
  return errors;
}
function tcSyncButtons(){
  var compactErrors=tcCompactInputErrors();
  var valid=typeof previewCanStart==='function'?previewCanStart():(tcIsCurb()?(S.edgeCount||0)>0:(S.mode==='terrain'||(S.faceCount||0)>0));
  valid=valid&&!compactErrors.length;
  var busy=!!S.busy,preview=!!S.preview,gen=tc$('generate'),pre=tc$('preview');
  if(gen){gen.disabled=busy||!valid;var noun=tcIsCurb()?'curb':tcIsJointed()?'pavement':S.mode==='stone'?'stone':S.mode==='panel'?'panels':S.mode==='terrain'?'terrain':S.mode==='roof'?'roof':'tiles';var genLabel=gen.querySelector('span');if(genLabel)genLabel.textContent=(S.generated?'Update ':'Generate ')+noun;}
  if(gen&&S.generated)gen.querySelector('span').textContent='Update surface';
  if(pre){pre.disabled=busy||(!preview&&!valid);pre.classList.toggle('selected',preview);pre.setAttribute('aria-pressed',preview?'true':'false');pre.querySelector('span').textContent='Live preview';pre.setAttribute('title',preview?'Turn off live preview in SketchUp':'Turn on live preview in SketchUp');pre.setAttribute('aria-label','Live preview in SketchUp: '+(preview?'on':'off'));}
  var load=tc$('load-selection');if(load){load.textContent=S.generated?'Edit selected surface':'Load surface settings';load.disabled=busy;load.setAttribute('title','Select a Tile Crafter surface in SketchUp, then load its settings for editing.');load.classList.toggle('edit-selected',!!S.generated);}
  var rem=tc$('remove-surface');if(rem){rem.hidden=!S.generated;rem.disabled=busy;rem.setAttribute('title','Delete the selected Tile Crafter surface and restore the face it was built on. Undo brings it back.');}
  tcApp.classList.toggle('preview-live',preview);
  var status=tc$('footer-status');if(status)status.textContent=busy?(S.generated?'Updating surface…':'Generating…'):compactErrors.length?'Correct the highlighted settings':!valid?'Waiting for selection':preview?(S.previewMessage||'Live preview on · edits update in SketchUp'):S.generated&&S.dirty?'Modified · ready to update':S.generated?'Surface ready to update':'Ready to generate';
  if(status&&root.querySelector('[aria-invalid="true"]'))status.textContent='Correct the highlighted settings';
  var prog=tc$('progress');if(prog)prog.hidden=!busy;
}
function tcSyncToast(message){if(!message)return;var t=tc$('toast');if(!t)return;clearTimeout(tcToastTimer);t.textContent=String(message);t.hidden=false;tcToastTimer=setTimeout(function(){t.hidden=true;},4200);}
var tcTextureImage=null,tcTextureUrl='',tcRotation=0,tcThumbnailImages={};
function tcSeed(n){var s=Math.sin(n*12.9898+(S.stoneSeed||0)*23.7)*43758.5453;return s-Math.floor(s);}
function tcTone(hex,amount){var v=String(hex||'#d5d0c4').replace('#',''),out='#';for(var i=0;i<6;i+=2){var n=parseInt(v.substr(i,2),16);if(isNaN(n))n=200;n=Math.round(Math.max(0,Math.min(255,n+amount)));out+=('0'+n.toString(16)).slice(-2);}return out;}
function tcProfileThumbnail(base){
  var p=tcCurrentProfile();if(tcIsCurb()){var nodes=document.querySelectorAll('#curb_grid .pat-btn');for(var i=0;i<nodes.length;i++)if(nodes[i].getAttribute('data-curb')===S.curbProfile){var svg=nodes[i].querySelector('svg');p={id:S.curbProfile,svg:svg?svg.outerHTML:''};break;}}
  if(!p.svg)return null;var key=(S.mode||'tile')+':'+p.id+':'+(p.ratio||0)+base;if(tcThumbnailImages[key])return tcThumbnailImages[key];
  var img=new Image();tcThumbnailImages[key]=img;img.onload=tcDraw;img.onerror=function(){tcSyncToast('Profile preview unavailable.');tcDraw();};var markup=p.svg;if(markup.indexOf('xmlns=')<0)markup=markup.replace('<svg ','<svg xmlns="http://www.w3.org/2000/svg" ');img.src='data:image/svg+xml;charset=utf-8,'+encodeURIComponent(markup.replace(/currentColor/g,base));return img;
}
function tcDraw(){
if(tcApp.querySelector('.preview-region').hidden)return;
var mode=S.mode||'tile',factor=S.mmFactor||1;
var state={mode:mode,profile:tcCurrentProfile().id,scheme:S.color_scheme||'original',color:tcColorHex(mode==='terrain'?'terrain':'tile'),color2:tcColorHex('tile2'),color3:tcColorHex('tile3'),grout_color:tcColorHex('grout'),joint:tcBindValue('joint'),stone_grass:tcBool('stone_grass',false),grout:tcNum('grout',2)/factor,tile_w:tcNum('tile_w',600)/factor,tile_h:tcNum('tile_h',600)/factor,shade_count:tcNum('shade_count',1),seed:S.stoneSeed||0,panel_orient:S.panelOrient||'v',orientation:S.orient||'h',stagger:(S.offset_ratio||0)*100,stagger_y:(S.offset_ratio_y||0)*100,offset_x:tcNum('offset_x',0)/factor,offset_y:tcNum('offset_y',0)/factor,texture:S.tileTexUrl||'',tex_span:tcBool('tex_span',false),randomize_texture:tcBool('randomize_texture',false)};
if(state.texture!==tcTextureUrl){tcTextureUrl=state.texture;tcTextureImage=null;if(tcTextureUrl){tcTextureImage=new Image();tcTextureImage.onload=tcDraw;tcTextureImage.onerror=function(){tcTextureImage=null;tcSyncToast('Texture preview unavailable; using solid color.');tcDraw();};tcTextureImage.src=tcTextureUrl;}}
var textureImage=tcTextureImage,rotation=tcRotation;
var canvas=tc$('surface'),w=canvas.clientWidth||324,h=canvas.clientHeight||116,dpr=window.devicePixelRatio||1;canvas.width=w*dpr;canvas.height=h*dpr;var c=canvas.getContext('2d');c.scale(dpr,dpr);var tex=document.createElement('canvas');tex.width=420;tex.height=290;var g=tex.getContext('2d');var base=state.scheme==='original'&&['tile','stone'].indexOf(state.mode)>=0?'#d5d0c4':state.color;g.fillStyle=state.joint==='grass'||state.stone_grass?'#6f7b57':state.grout_color;g.fillRect(0,0,420,290);var gap=Math.max(1,Math.min(9,state.grout*.32)),tw=Math.max(20,Math.min(180,state.tile_w*.12)),th=Math.max(15,Math.min(140,state.tile_h*.12));
function fill(i,row){var col=base;if(state.scheme==='checker')col=(i+row)%2?state.color2:base;if(state.scheme==='alt_rows')col=row%2?state.color2:base;if(state.scheme==='random')col=[base,state.color2,state.color3][Math.floor(tcSeed(i+row*17)*3)];return tcTone(col,state.shade_count>1?(Math.floor(tcSeed(i+row*23)*state.shade_count)/(state.shade_count-1)-.5)*30:0)}
function rect(x,y,a,b,i,row){g.fillStyle=fill(i,row);g.fillRect(x+gap/2,y+gap/2,a-gap,b-gap);if(state.scheme==='single'&&state.texture&&textureImage&&textureImage.complete&&textureImage.naturalWidth){g.save();g.beginPath();g.rect(x+gap/2,y+gap/2,a-gap,b-gap);g.clip();if(state.tex_span){g.drawImage(textureImage,0,0,420,290)}else{if(state.randomize_texture){g.translate(x+a/2,y+b/2);g.scale(tcSeed(i+row*33)>.5?-1:1,tcSeed(i+row*37)>.5?-1:1);g.drawImage(textureImage,-a/2,-b/2,a,b)}else g.drawImage(textureImage,x+gap/2,y+gap/2,a-gap,b-gap)}g.restore()}g.strokeStyle='rgba(255,255,255,0.2)';g.lineWidth=.7;g.strokeRect(x+gap/2+.4,y+gap/2+.4,a-gap-.8,b-gap-.8)}
if(state.mode==='terrain'){g.fillStyle='#b8bc98';g.fillRect(0,0,420,290);for(var j=0;j<23;j++){g.beginPath();for(var x=0;x<=420;x+=3){var y=j*17+Math.sin(x/80+state.seed+j*.18)*23+Math.sin(x/36+j)*5;g.lineTo(x,y)}g.strokeStyle=j%3===0?'#737f5d':'#9da682';g.lineWidth=j%3===0?1.2:.6;g.stroke()}}
else if(state.mode==='tile'&&state.profile==='tile_custom'){tcDrawCustom(g,state,fill);}
else if((state.mode==='stone'||state.mode==='roof'||tcIsCurb()||state.mode==='panel'&&state.profile!=='panel_slat'||state.mode==='tile'&&['grid','diagonal','herringbone','herringbone90','chevron','tile_wood_plank','tile_hexagon'].indexOf(state.profile)<0)){var img=tcProfileThumbnail(base);if(img&&img.complete&&img.naturalWidth){var size=state.mode==='roof'?110:145;for(var y=0;y<290;y+=size)for(var x=0;x<420;x+=size)g.drawImage(img,x,y,size,size)}else if(state.mode==='stone'){for(var r=-1;r<8;r++){var y=r*47,x=(r%2)*-27;for(var i=0;x<440;i++){var ww=45+tcSeed(i+r*41)*40;g.fillStyle=fill(i,r);g.beginPath();g.moveTo(x+gap+6,y+gap);g.lineTo(x+ww-gap-4,y+gap+tcSeed(i)*5);g.lineTo(x+ww-gap,y+37);g.lineTo(x+ww*.6,y+47-gap);g.lineTo(x+gap,y+39);g.closePath();g.fill();x+=ww}}}else{g.fillStyle=base;g.fillRect(0,0,420,290)}}
else if(state.mode==='panel'){for(var i=0;i<30;i++){if(state.panel_orient==='v')rect(i*19,0,16,290,i,0);else rect(0,i*19,420,16,i,0)}}
else if(state.profile==='herringbone'||state.profile==='herringbone90'||state.profile==='chevron'){g.save();g.translate(210,145);g.rotate(Math.PI/4);for(var r=-12;r<12;r++)for(var i=-12;i<12;i++){var x=i*48+r*24,y=r*24-i*48;rect(x,y,48,24,i,r);rect(x+48,y,24,48,i+1,r)}g.restore()}
else if(state.profile==='tile_hexagon'){for(var r=-1;r<7;r++)for(var i=-1;i<10;i++){var x=i*45+(r%2)*22.5,y=r*39;g.fillStyle=fill(i,r);g.beginPath();for(var k=0;k<6;k++){var a=Math.PI/3*k+Math.PI/6;g.lineTo(x+Math.cos(a)*(25-gap/2),y+Math.sin(a)*(25-gap/2))}g.closePath();g.fill()}}
else{var roof=state.mode==='roof';for(var r=-1;r<Math.ceil(290/th)+1;r++){var off=(r*state.stagger/100*tw)%tw;for(var i=-2;i<Math.ceil(420/tw)+2;i++)rect(i*tw+off+state.offset_x*.12,r*th+(i*state.stagger_y/100*th)%th+state.offset_y*.12,tw,th,i,r);if(roof){g.fillStyle='rgba(53,66,51,0.2078431373)';g.fillRect(0,r*th,420,3)}}}
c.save();c.translate(w/2,h/2-1);c.scale(.85,.76);c.shadowColor='rgba(38,57,33,0.1960784314)';c.shadowBlur=13;c.shadowOffsetY=8;c.beginPath();c.moveTo(-125,6);c.lineTo(8,-42);c.lineTo(132,4);c.lineTo(-3,54);c.closePath();c.fillStyle='#b6bdac';c.fill();c.shadowColor='transparent';c.beginPath();c.moveTo(-125,6);c.lineTo(-125,10);c.lineTo(-3,57);c.lineTo(132,8);c.lineTo(132,4);c.lineTo(-3,53);c.closePath();c.fillStyle='#a5ad9d';c.fill();c.transform(.317,-.115,.427,.163,-125,6);c.beginPath();c.rect(0,0,420,290);c.clip();var effectiveRotation=rotation+(state.mode==='tile'&&state.orientation==='v'?90:state.profile==='diagonal'?45:0);if(effectiveRotation){c.translate(210,145);c.rotate(effectiveRotation*Math.PI/180);c.translate(-210,-145)}c.drawImage(tex,0,0);c.restore();
// Small axis marker keeps this visually close to a modeling tool.
c.save();c.translate(14,h-14);c.lineWidth=.8;[['#a07764',9,4],['#829474',-5,4],['#8293a2',0,-8]].forEach(function(axis){c.strokeStyle=axis[0];c.beginPath();c.moveTo(0,0);c.lineTo(axis[1],axis[2]);c.stroke();});c.restore();}
function tcRefresh(render){if(!window.S)return;tcSampleSync();tcUpdateModified();tcSyncHeader();tcSyncSurfacePicker();tcSyncSelection();tcSyncButtons();if(render)tcRenderSettings();tcFormatVisibleLengths();if(tcRenderTimer)clearTimeout(tcRenderTimer);tcRenderTimer=setTimeout(tcDraw,0);}
function tcSetSchemeFromColor(){if(S.color_scheme==='original')S.color_scheme='single';}
function tcCommitNumber(target){
  if(target.getAttribute('data-native-length')){tcParseNativeLength(target,false);return;}
  var bind=target.getAttribute('data-bind'),raw=String(target.value==null?'':target.value).trim();
  // A blank number input is valid HTML by default, but it is not a valid Tile
  // Crafter setting. Keep the adapter from silently falling back to the old
  // off-screen value when the user clears a field mid-edit.
  if(raw===''||!isFinite(Number(raw))){target.setAttribute('aria-invalid','true');tcRememberCompactError(target);tcSyncButtons();return;}
  if(target.validity&& !target.validity.valid){target.setAttribute('aria-invalid','true');tcRememberCompactError(target);tcSyncButtons();return;}
  if(target.validity&&target.validity.valid){
    if(target.hasAttribute('data-field-error')){
      var errorId=target.getAttribute('data-field-error'),note=tc$(errorId),described=(target.getAttribute('aria-describedby')||'').split(/\s+/).filter(function(id){return id&&id!==errorId;});
      if(described.length)target.setAttribute('aria-describedby',described.join(' '));else target.removeAttribute('aria-describedby');
      target.removeAttribute('data-field-error');if(note&&note.parentNode)note.parentNode.removeChild(note);
    }
    target.removeAttribute('aria-invalid');
  }
  tcForgetCompactError(bind);
  tcSetBinding(bind,Number(raw),'number');
}
function tcCommitHex(target){
  var bind=target.getAttribute('data-hex-bind'),raw=String(target.value||'').trim();if(!/^#[0-9a-f]{6}$/i.test(raw)){target.value=tcColorHex(bind);return;}if(bind==='tile'||bind==='tile2'||bind==='tile3'||bind==='terrain')tcSetSchemeFromColor();tcSetColor(bind,raw.toUpperCase());
}
function tcBindEvents(){
  tcEnsureSettingsButton();
  tc$('mode-open').onclick=tcModePicker;tc$('presets-open').onclick=tcPresetPicker;tc$('settings-open').onclick=tcSettingsPicker;tc$('overlay-back').onclick=tcCloseOverlay;
  tcPreviewFocus();
  tc$('surface').addEventListener('keydown',tcPreviewKeydown);
  tc$('surface').addEventListener('mousedown',function(){tc$('surface').focus();});
  tc$('preview').onclick=function(){var compactErrors=tcCompactInputErrors();if(compactErrors.length&&!S.preview){tcShowCompactInputErrors();tcRefresh(false);return;}if(typeof togglePreview==='function')togglePreview();tcRefresh(false);};
  tc$('generate').onclick=function(){if(tcShowCompactInputErrors().length){tcRefresh(false);return;}if(typeof generate==='function')generate();tcRefresh(false);};
  tc$('load-selection').onclick=function(){if(typeof loadFromSelection==='function')loadFromSelection();};
  // Edit-mode action, added at runtime so the approved SHELL markup stays sealed.
  var tcLoadBtn=tc$('load-selection');if(tcLoadBtn&&!tc$('remove-surface')){var tcRemoveBtn=document.createElement('button');tcRemoveBtn.type='button';tcRemoveBtn.className='text-btn';tcRemoveBtn.id='remove-surface';tcRemoveBtn.hidden=true;tcRemoveBtn.textContent='Remove & restore face';tcLoadBtn.parentNode.insertBefore(tcRemoveBtn,tcLoadBtn);}
  tc$('remove-surface').onclick=function(){if(S.busy)return;if(typeof rubyCall==='function')rubyCall('remove_surface',modeKey());};
  tc$('rotate-preview').onclick=function(){tcRotation=(tcRotation+90)%360;tcDraw();};
  tc$('close').onclick=function(){if(typeof closeDialog==='function')closeDialog();};
  tc$('collapse').onclick=function(){tcApp.classList.toggle('collapsed');var c=tcApp.classList.contains('collapsed');tc$('collapse').setAttribute('aria-label',c?'Expand panel':'Collapse panel');tc$('collapse').title=c?'Expand panel':'Collapse panel';};
  tc$('reopen').onclick=function(){tc$('closed').hidden=true;tc$('close').focus();};
  root.addEventListener('click',function(e){
    var b=e.target&&e.target.closest?e.target.closest('button'):null;if(!b||!root.contains(b))return;
    var tab=b.getAttribute('data-tab');if(tab){tcTab=tab;var tabs=root.querySelectorAll('.tab');for(var ti=0;ti<tabs.length;ti++){var on=tabs[ti].getAttribute('data-tab')===tcTab;tabs[ti].classList.toggle('active',on);tabs[ti].setAttribute('aria-selected',on?'true':'false');tabs[ti].tabIndex=on?0:-1;}if(b.id)tc$('settings-panel').setAttribute('aria-labelledby',b.id);tcRenderSettings();tc$('settings-panel').scrollTop=0;var workspace=tc$('workspace-scroll');if(workspace)workspace.scrollTop=Math.max(0,tcApp.querySelector('.tabs').offsetTop-workspace.offsetTop);return;}
    var theme=b.getAttribute('data-theme');if(theme){tcSetTheme(theme);return;}
    var mode=b.getAttribute('data-mode-choice');if(mode){var layoutTab=root.querySelector('[data-tab="layout"]');if(layoutTab)layoutTab.click();tcSetMode(mode);return;}
    var profile=b.getAttribute('data-profile-choice');if(profile){
      tcChooseProfile(profile,b.getAttribute('data-profile-ratio')||0);
      var settings=tc$('settings-panel');if(settings)settings.scrollTop=0;
      return;
    }
    var sw=b.getAttribute('data-swatch-bind');if(sw){tcSetSchemeFromColor();tcSetColor(sw,b.getAttribute('data-swatch-value'));tcRenderSettings();return;}
    var eye=b.getAttribute('data-eyedrop-bind');if(eye){
      if(!window.EyeDropper){var nativeColor=tc$('tc-color-'+eye);if(nativeColor)nativeColor.click();return;}
      try{new window.EyeDropper().open().then(function(result){if(result&&result.sRGBHex){tcSetColor(eye,result.sRGBHex);tcRenderSettings();}}).catch(function(error){if(error&&error.name!=='AbortError')showError('Could not open the screen color picker.');});}
      catch(error){showError('Could not open the screen color picker.');}return;
    }
    var seg=b.getAttribute('data-segment-bind');if(seg){tcSetBinding(seg,b.getAttribute('data-segment-value'),'segment');tcRenderSettings();return;}
    var action=b.getAttribute('data-action');if(action){
      if(action.indexOf('section-')===0){tcResetSection(action.slice(8));}
      else if(action==='profile-defaults'){if(typeof applyRecommendedDefaults==='function')applyRecommendedDefaults();tcRefresh(true);}
      else if(action==='finish-colors'){tcResetFinishColors();}
      else if(action==='custom-capture'){if(typeof rubyCall==='function')rubyCall('capture_custom_tile');}
      else if(action==='reshuffle'){if(typeof reshuffleStone==='function')reshuffleStone();tcRefresh(true);}
      else if(action==='reset'){if(typeof resetDefaults==='function')resetDefaults();}
      else if(action==='swap-colors'){if(typeof swapColors==='function')swapColors();else{var tmp=S.tile_rgb;S.tile_rgb=S.tile2_rgb;S.tile2_rgb=tmp;afterChange();}tcRenderSettings();}
      else if(action==='upload'){if(typeof pickTileImage==='function')pickTileImage();}
      else if(action==='remove-image'){if(typeof clearTileImage==='function')clearTileImage();}
      else if(action==='material'){var materialTab=root.querySelector('[data-tab="material"]');if(materialTab){materialTab.click();materialTab.focus();}}
      else if(action==='save-preset'){
        if(tcShowCompactInputErrors().length){tcRefresh(false);return;}
        var presetName=tc$('preset-name'),name=presetName?String(presetName.value||'').trim():'';
        if(!name){tcSyncToast('Give your preset a name.');if(presetName)presetName.focus();return;}
        if(typeof savePreset==='function'&&savePreset(name)===false)tcSyncToast('Open Tile Crafter in SketchUp to save presets.');
      }
      return;
    }
    var load=b.getAttribute('data-load-preset');if(load!=null){var ps=tcLegacy('preset_select');if(ps){ps.value=load;if(typeof loadPreset==='function')loadPreset();}tcCloseOverlay();return;}
    var del=b.getAttribute('data-delete-preset');if(del!=null){var pd=tcLegacy('preset_select');if(pd){pd.value=del;if(typeof deletePreset==='function')deletePreset();}return;}
    var szw=b.getAttribute('data-size-w');if(szw!=null){tcSetBinding('tile_w',Number(szw),'number');tcSetBinding('tile_h',Number(b.getAttribute('data-size-h')),'number');tcRenderSettings();return;}
  });
  root.addEventListener('input',function(e){
    var t=e.target;if(!t)return;
    if(t.getAttribute('data-range-bind')){tcSetRange(t);return;}
    if(t.getAttribute('data-hex-bind')){if(/^#[0-9a-f]{6}$/i.test(t.value))tcCommitHex(t);return;}
    if(t.getAttribute('data-bind')){tcCommitNumber(t);return;}
  });
  root.addEventListener('change',function(e){
    var t=e.target;if(!t)return;
    if(t.hasAttribute('data-native-length')){tcParseNativeLength(t,true);return;}
    if(t.getAttribute('data-bind')){var raw=String(t.value==null?'':t.value).trim();if(raw!==''&&isFinite(Number(raw)))tcSetBinding(t.getAttribute('data-bind'),Number(raw),'number-commit');return;}
    if(t.getAttribute('data-toggle-bind')){tcSetBinding(t.getAttribute('data-toggle-bind'),t.checked,'checkbox');tcRefresh(true);return;}
    if(t.getAttribute('data-select-bind')){tcSetBinding(t.getAttribute('data-select-bind'),t.value,'select');tcRefresh(true);return;}
    if(t.getAttribute('data-color-bind')){tcSetColor(t.getAttribute('data-color-bind'),t.value);tcRenderSettings();return;}
    if(t.getAttribute('data-hex-bind')){tcCommitHex(t);tcRenderSettings();return;}
  });
  root.addEventListener('focusout',function(e){if(e.target&&e.target.hasAttribute('data-native-length'))tcFormatVisibleLengths();});
  root.addEventListener('keydown',function(e){
    var card=e.target&&e.target.closest?e.target.closest('.surface-type-card'):null;
    if(card&&!tc$('overlay').hidden)return;
    if(card&&(e.key==='ArrowLeft'||e.key==='ArrowRight'||e.key==='ArrowUp'||e.key==='ArrowDown')){
      var cards=Array.prototype.slice.call(root.querySelectorAll('.surface-type-card')),index=cards.indexOf(card),direction=(e.key==='ArrowLeft'||e.key==='ArrowUp')?-1:1;
      if(index>=0&&cards.length){e.preventDefault();e.stopPropagation();var next=cards[(index+direction+cards.length)%cards.length];next.focus();next.click();}
      return;
    }
    var tab=e.target&&e.target.closest?e.target.closest('.tab[data-tab]'):null;if(!tab||!tc$('overlay').hidden)return;
    var tabs=Array.prototype.slice.call(root.querySelectorAll('.tab[data-tab]')),index=tabs.indexOf(tab),next=index;
    if(e.key==='ArrowRight')next=(index+1)%tabs.length;else if(e.key==='ArrowLeft')next=(index+tabs.length-1)%tabs.length;else if(e.key==='Home')next=0;else if(e.key==='End')next=tabs.length-1;else return;
    e.preventDefault();e.stopPropagation();tabs[next].click();tabs[next].focus();
  });
  document.addEventListener('keydown',tcGlobalShortcutKeydown);
  document.addEventListener('keydown',function(e){
    var overlay=tc$('overlay');if(overlay.hidden)return;
    if(e.key==='Escape'){e.preventDefault();e.stopPropagation();tcCloseOverlay();return;}
    if(e.key==='Tab'){
      var nodes=overlay.querySelectorAll('button,input,select,textarea,a[href],[tabindex]'),focusable=[];
      for(var i=0;i<nodes.length;i++)if(!nodes[i].disabled&&nodes[i].tabIndex>=0&&nodes[i].getClientRects().length)focusable.push(nodes[i]);
      if(!focusable.length){e.preventDefault();tc$('overlay-back').focus();return;}
      var current=document.activeElement,index=focusable.indexOf(current),next=e.shiftKey?index-1:index+1;
      if(index<0||next<0||next>=focusable.length){e.preventDefault();focusable[e.shiftKey?focusable.length-1:0].focus();}
    }
  },true);
}
function tcInstallWrappers(){
  if(window.__tcCompactInstalled)return;window.__tcCompactInstalled=true;
  var legacyRoot=tcLegacy('tc-legacy-root');
  function hideLegacyControls(){if(!legacyRoot)return;legacyRoot.setAttribute('aria-hidden','true');legacyRoot.setAttribute('inert','');var controls=legacyRoot.querySelectorAll('a[href],button,input,select,textarea,[tabindex]');for(var i=0;i<controls.length;i++)controls[i].tabIndex=-1;}
  hideLegacyControls();
  function wrap(name,render,toast){var old=window[name];if(typeof old!=='function')return;window[name]=function(){if(name==='init'){tcInvalidCompactFields={};tcLengthCache={};tcLengthEpoch++;}if(name==='setTileImage'&&arguments[0]&&arguments[0].name&&!arguments[1]&&(S.mode==='tile'||S.mode==='stone')&&S.color_scheme!=='single')setScheme('single');var result=old.apply(window,arguments);hideLegacyControls();if(toast){var msg=arguments.length?arguments[0]:'';if(msg)tcSyncToast(msg);}tcRefresh(!!render);return result;};}
  wrap('afterChange',false,false);wrap('init',true,false);wrap('setMode',true,false);wrap('setPresets',false,false);wrap('setTileImage',true,false);wrap('setPreviewState',false,false);wrap('setLoading',false,false);wrap('tcProgress',false,false);wrap('onGenerated',false,false);wrap('onError',false,true);wrap('showOk',false,true);wrap('showError',false,true);
  var selectionChanged=window.setFaceCount;if(typeof selectionChanged==='function')window.setFaceCount=function(){var hadFace=(S.faceCount||0)>0,result=selectionChanged.apply(window,arguments);hideLegacyControls();tcRefresh(false);if(S.mode==='terrain'&&hadFace!==((S.faceCount||0)>0))tcRenderSettings();return result;};
  window.showValidationErrors=function(errors){
    errors=errors||[];if(!errors.length)return;clearValidationErrors();
    function fieldId(id){if(/^tc-/.test(id))return id;var bind=id==='stone_scale'?'stone_scale_mm':id==='shape_seed'?'seed':id;return 'tc-f-'+bind;}
    var firstId=fieldId(errors[0].id),first=tc$(firstId);
    if(!first){var contents={layout:tcLayoutHtml(),material:tcMaterialHtml(),details:tcDetailsHtml()};for(var tab in contents)if(contents[tab].indexOf('id="'+firstId+'"')>=0){var tabButton=root.querySelector('[data-tab="'+tab+'"]');if(tabButton)tabButton.click();break;}}
    showError(errors.map(function(error){return error.message;}).join(' '));
    first=null;
    for(var i=0;i<errors.length;i++){
      var el=tc$(fieldId(errors[i].id));if(!el||!root.contains(el))continue;
      var details=el.parentNode;while(details&&details!==root){if(details.tagName==='DETAILS')details.open=true;details=details.parentNode;}
      var id=el.id+'-error',note=document.createElement('div');note.id=id;note.className='field-error';note.textContent=errors[i].message;
      var row=el.closest('.row'),shell=el.closest('.number-shell'),host=row?row.parentNode:shell?shell.parentNode:el.parentNode;
      if(row)host.insertBefore(note,row.nextSibling);else host.appendChild(note);
      el.setAttribute('aria-invalid','true');el.setAttribute('data-field-error',id);el.setAttribute('aria-describedby',((el.getAttribute('aria-describedby')||'')+' '+id).trim());if(!first)first=el;
    }
    if(first){first.focus();try{first.scrollIntoView({block:'center'});}catch(ignore){}}
    var status=tc$('footer-status');if(status)status.textContent='Correct the highlighted settings';
  };
}
tcInstallSurfaceChrome();
// Keep the legacy canvas hooks mounted, but remove the sample from the UI
// and skip its rendering. The actual SketchUp live preview is independent.
tcInspectorInstall();
// One scrolling workspace keeps expanded libraries from consuming the entire
// settings viewport. Header, actions and overlays remain outside the scroller.
var workspace=document.createElement('div');workspace.id='workspace-scroll';workspace.className='workspace-scroll';
var firstSection=tcApp.querySelector('.modebar'),footer=tcApp.querySelector('.footer');
tcApp.insertBefore(workspace,firstSection);
while(firstSection&&firstSection!==footer){var nextSection=firstSection.nextSibling;workspace.appendChild(firstSection);firstSection=nextSection;}
tcApplyTheme(tcReadTheme(),false);tcWatchTheme();
// Track actual input intent; never blur controls, so slider arrows and typing
// continue working after a pointer interaction, including on legacy hosts.
function tcPointerFocus(){root.classList.add('tc-pointer-focus');}
document.addEventListener('mousedown',tcPointerFocus,true);
document.addEventListener('touchstart',tcPointerFocus,true);
document.addEventListener('keydown',function(event){
  if(!event.altKey&&!event.ctrlKey&&!event.metaKey)root.classList.remove('tc-pointer-focus');
},true);
tcBindEvents();tcInstallWrappers();tcRefresh(true);
window.addEventListener('resize',tcDraw);
})();
/* Readable in-document tooltips for SketchUp's Windows and macOS dialogs.
 * ES5; no recipe, native bridge, or camera state is changed.
 */
(function () {
  "use strict";
  if (!document.body || document.getElementById("bogdan-ui-tooltip")) return;
  var tip = document.createElement("div"), css = document.createElement("style");
  tip.id = "bogdan-ui-tooltip"; tip.setAttribute("role", "tooltip"); tip.hidden = true;
  css.textContent = "#bogdan-ui-tooltip{position:fixed;z-index:2147483647;pointer-events:none;box-sizing:border-box;max-width:calc(100vw - 24px);padding:8px 11px;border:1px solid #526a7c;border-radius:6px;background:#172b3b;color:#fff;box-shadow:0 3px 12px rgba(0,0,0,.25);font:12px/1.4 Arial,sans-serif;white-space:normal;overflow-wrap:break-word;}#bogdan-ui-tooltip[hidden]{display:none!important;}";
  document.head.appendChild(css); document.body.appendChild(tip);
  var target = null, timer = null, description = null;
  function hide() {
    clearTimeout(timer); tip.hidden = true;
    if (target) {
      if (description === null) target.removeAttribute("aria-describedby");
      else target.setAttribute("aria-describedby", description);
    }
    target = null;
  }
  function capture(node) {
    if (!node || !node.getAttribute || !node.hasAttribute("title")) return;
    node.setAttribute("data-bogdan-tooltip", node.getAttribute("title"));
    // Preserve title-only accessible names on icon buttons and embedded views.
    if (node.getAttribute("data-bogdan-tooltip-label") === "true" ||
        (/^(BUTTON|A|IFRAME)$/.test(node.tagName) && !node.getAttribute("aria-label") &&
         !node.getAttribute("aria-labelledby") && !String(node.textContent || "").trim())) {
      node.setAttribute("aria-label", node.getAttribute("title"));
      node.setAttribute("data-bogdan-tooltip-label", "true");
    }
    node.removeAttribute("title");
  }
  function scan(root) {
    capture(root);
    if (root.querySelectorAll) Array.prototype.forEach.call(root.querySelectorAll("[title]"), capture);
  }
  function show(event) {
    var node = event.target;
    while (node && node !== document && !(node.getAttribute && node.getAttribute("data-bogdan-tooltip"))) node = node.parentNode;
    if (!node || node === document || node === target) return;
    hide(); target = node; description = node.getAttribute("aria-describedby");
    timer = setTimeout(function () {
      if (!document.documentElement.contains(node)) return hide();
      tip.textContent = node.getAttribute("data-bogdan-tooltip");
      if (!tip.textContent) return hide();
      node.setAttribute("aria-describedby", (description ? description + " " : "") + tip.id);
      tip.hidden = false;
      var anchor = node.getBoundingClientRect(), box = tip.getBoundingClientRect();
      tip.style.left = Math.max(8, Math.min(anchor.left, window.innerWidth - box.width - 8)) + "px";
      tip.style.top = Math.max(8, anchor.top >= box.height + 12 ? anchor.top - box.height - 8 : Math.min(anchor.bottom + 8, window.innerHeight - box.height - 8)) + "px";
    }, event.type === "focusin" ? 0 : 350);
  }
  document.addEventListener("mouseover", show);
  document.addEventListener("focusin", show);
  document.addEventListener("mouseout", function (event) {
    if (target && (!event.relatedTarget || !target.contains(event.relatedTarget))) hide();
  });
  document.addEventListener("focusout", hide);
  document.addEventListener("mousedown", hide, true);
  document.addEventListener("scroll", hide, true);
  document.addEventListener("keydown", function (event) { if (event.key === "Escape" || event.keyCode === 27) hide(); });
  window.addEventListener("blur", hide); window.addEventListener("resize", hide);
  scan(document);
  if (window.MutationObserver) new MutationObserver(function (records) {
    records.forEach(function (record) {
      if (record.type === "attributes") {
        capture(record.target);
        if (record.target === target) hide();
      } else Array.prototype.forEach.call(record.addedNodes, scan);
    });
    if (target && !document.documentElement.contains(target)) hide();
  }).observe(document.body, {subtree:true, childList:true, attributes:true, attributeFilter:["title"]});
}());
