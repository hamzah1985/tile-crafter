#!/usr/bin/env node
'use strict';
const assert=require('assert'),fs=require('fs'),vm=require('vm'),path=require('path');
const dir=path.join(__dirname,'../tile_crafter'),html=fs.readFileSync(path.join(dir,'dialog.html'),'utf8'),source=fs.readFileSync(path.join(dir,'redesign.js'),'utf8');
function fn(name){const a=source.indexOf('function '+name+'('),b=source.indexOf('\nfunction ',a+1);assert(a>=0&&b>a,name);return source.slice(a,b);}
const elements={};for(const tag of html.match(/<input\b[^>]*>/g)||[]){const attr=n=>(tag.match(new RegExp('\\b'+n+'="([^"]*)"'))||[])[1],id=attr('id');if(id)elements[id]={id,value:attr('value')||'',checked:/\bchecked\b/.test(tag),type:attr('type'),dispatchEvent(){}};}
const c=vm.createContext({document:{addEventListener(){},querySelectorAll(){return[];},getElementById(id){return elements[id];}},setTimeout(){},clearTimeout(){},Event:function(){}});c.window=c;c.addEventListener=()=>{};
vm.runInContext(html.match(/<script>([\s\S]*?)<\/script>/)[1],c);
for(const name of ['tc$','tcEsc','tcLegacy','tcNum','tcBool','tcBindValue','tcDispatch','tcSetBinding','tcIsCurb','tcIsJointed','tcProfileDefaults','tcRecommendedBindings','tcSectionKeys','tcSettingDifferent','tcResetSection','tcJointMetrics','tcRecessValue','tcCompactScope','tcCaptureFinish','tcRestoreFinish','tcCompactFieldRelevant'])vm.runInContext(fn(name),c);
Object.assign(c,{afterChange(){},tcSampleSync(){},tcRenderSettings(){},tcRefresh(){},tcSyncToast(){},refreshColor(){},updateSchemeUI(){},setBondSliders(){},tcInvalidCompactFields:{}});
let cases=0;
for(const [mode,layout,mult] of [['tile','grid',1],['stone','stone_fieldstone',.75],['stone','stone_ledge',.5],['road','tile_jointed',1]]){
  for(const factor of [1,.1,.001,1/25.4,1/304.8]){
    c.S.mode=mode;c.S.layout=layout;c.S.stoneType=layout;c.S.mmFactor=factor;
    elements.depth.value=20*factor;elements.corner_r.value=1;
    for(const fill of [10,40,85,95]){
      elements.grout_fill.value=fill;
      const recess=c.tcRecessValue(),metrics=c.tcJointMetrics();
      assert(Math.abs(recess-Math.max(metrics.min,20*(1-fill/100*mult)*factor))<.0001);
      c.tcSetBinding('joint_recess',recess,'number-commit');
      // Saturated bevels may map to the minimum fill that reaches the shoulder.
      assert(Math.abs(c.tcRecessValue()-recess)<.0001,JSON.stringify({mode,layout,factor,fill,recess,after:c.tcRecessValue(),saved:elements.grout_fill.value}));
      cases++;
    }
  }
}
c.S.mode='tile';c.S.layout='grid';c.S.mmFactor=1;c.S.offset_ratio=0;
elements.depth.value=22;elements.corner_r.value=4;elements.grout.value=9;elements.grout_fill.value=50;
c.tcInvalidCompactFields={'tile|grid|depth':{bind:'depth'},'tile|grid|joint_recess':{bind:'joint_recess'}};
c.tcResetSection('joints');assert.equal(elements.depth.value,22);assert.equal(elements.corner_r.value,4);assert.equal(elements.grout.value,2);assert.equal(elements.grout_fill.value,85);assert(c.tcInvalidCompactFields['tile|grid|depth']);assert(!c.tcInvalidCompactFields['tile|grid|joint_recess']);
c.S.tile_rgb=[11,22,33];c.S.color_scheme='random';c.S.tileTexName='My texture';elements.shade_count.value=7;
const finish=c.tcCaptureFinish();c.S.tile_rgb=[99,88,77];c.S.color_scheme='single';elements.shade_count.value=2;c.tcRestoreFinish(finish);
assert.deepEqual(Array.from(c.S.tile_rgb),[11,22,33]);assert.equal(c.S.color_scheme,'random');assert.equal(elements.shade_count.value,7);
elements.stone_grass.checked=false;elements.grout_fill.value=0;assert.equal(c.tcCompactFieldRelevant('joint_recess'),false);
elements.grout_fill.value=85;assert.equal(c.tcCompactFieldRelevant('joint_recess'),true);
console.log('Inspector verification passed ('+cases+' recess/unit cases, scoped resets, finish preservation, conditional validation).');
// Render every surface without a browser; ensure the renamed tabs keep all
// required bindings and do not introduce duplicate controls in one panel.
for(const name of ['tcUnit','tcNumBox','tcNumber','tcRowNumber','tcRange','tcToggle','tcSelect','tcSegment','tcDetail','tcSection','tcAction','tcColorHex','tcColorRow','tcOpenSection','tcInspectorSection','tcEdgeChoices','tcJointsHtml','tcLayoutHtml','tcDetailsHtml','tcMaterialHtml','tcTextureControls','tcLegacyLayoutHtml','tcLegacyDetailsHtml'])vm.runInContext(fn(name),c);
c.tcIcon=markup=>'<svg>'+markup+'</svg>';
c.tcCurrentProfile=()=>({id:c.S.layout,label:'Test'});c.tcCurbProfiles=()=>[['curb_half_battered','Half Battered']];
for(const [mode,layout] of [['tile','grid'],['tile','tile_wood_plank'],['stone','stone_brick'],['roof','tile_roman'],['road','tile_curb'],['road','tile_jointed'],['panel','panel_shiplap'],['terrain','terrain_rolling']]){
 c.S.mode=mode;c.S.layout=layout;c.S.stoneType=layout;c.S.roofType=layout;c.S.panelType=layout;c.S.terrainType=layout;c.S.curbProfile='curb_half_battered';c.S.mmFactor=1;c.S.unit='mm';c.S.tileTexName=null;
 const layoutMarkup=c.tcLayoutHtml(),construction=c.tcDetailsHtml(),finishMarkup=c.tcMaterialHtml();
 for(const markup of [layoutMarkup,construction,finishMarkup]){const ids=Array.from(markup.matchAll(/\bid="([^"]+)"/g),m=>m[1]);assert.equal(new Set(ids).size,ids.length,mode+' duplicate field');assert(!markup.includes('NaN'),mode+' invalid displayed number');}
 assert(!layoutMarkup.includes('data-action="upload"'),mode+' duplicate image upload');
 assert(!finishMarkup.includes('tc-color-grout_color'),mode+' joints belong in Construction');
 if(mode!=='terrain'){assert(construction.includes('tc-f-'+(mode==='panel'?'panel_projection':'depth')),mode+' thickness missing');assert(!layoutMarkup.includes('tc-f-depth'),mode+' thickness remains in Layout');}
}
console.log('Inspector render verification passed (8 surface scenarios, unique fields and tab ownership).');

c.S.mode='tile';
c.S.layout='tile_versailles';
assert(!c.tcLayoutHtml().includes('tc-f-tile_h'),'Versailles has one base module');
c.S.mode='roof';
c.S.roofType='tile_roman';
assert.match(c.tcLayoutHtml(),/for="tc-f-tile_h">Tile length</);
assert(!c.tcLayoutHtml().includes('Base module'),'Roof does not inherit the Tiles layout labels');

for(const name of ['tcLengthMm','tcLengthNumber','tcLengthKey','tcFormatVisibleLengths','tcParseNativeLength',
  'tcPendingLengths','tcCompactKey','tcRememberCompactError','tcForgetCompactError','tcCompactInputErrors',
  'tcUpdateModified'])vm.runInContext(fn(name),c);

function lengthField(bind, value){
  const attributes={'data-bind':bind,'data-native-length':'true','data-length-valid':value,min:'0',max:'100000'};
  const field={value,getAttribute(key){return attributes[key]??null;},hasAttribute(key){return key in attributes;},
    setAttribute(key,val){attributes[key]=String(val);},removeAttribute(key){delete attributes[key];}};
  elements['tc-f-'+bind]=field;
  return field;
}

async function verifyNativeLengths(){
  const timers=new Map(),responses=[];
  let timerId=0,activeFields=[],ready=false;
  Object.assign(c,{
    tcTab:'details',tcLengthEpoch:0,tcLengthRequests:{},tcLengthCache:{},tcLengthFormatTimer:null,tcInvalidCompactFields:{},
    root:{querySelectorAll(selector){return selector==='[data-setting-section]'?[]:activeFields;},
      contains(field){return activeFields.includes(field);}},
    setTimeout(callback){timers.set(++timerId,callback);return timerId;},
    clearTimeout(id){timers.delete(id);},
    tcSyncButtons(){ready=c.tcCompactInputErrors().length===0;},
    Bridge:{get(action,payload){
      assert.equal(action,'parse_length');
      return new Promise(resolve=>responses.push({payload,resolve}));
    }}
  });
  function runTimers(){
    const tasks=Array.from(timers.values());
    timers.clear();
    tasks.forEach(run=>run());
  }
  c.S.mode='tile';c.S.layout='grid';c.S.nativeLengths=true;c.S.mmFactor=1;
  elements.grout_fill.value=85;elements.grout.value=2;
  const recess=lengthField('joint_recess','1.5 mm');
  activeFields=[recess];
  c.tcUpdateModified();
  c.tcSyncButtons();
  assert.equal(recess.value,'1.5 mm');
  assert(ready,'selection refresh keeps formatted recess valid');

  const width=lengthField('tile_w','100 mm');
  activeFields=[width];c.tcTab='layout';c.document.activeElement=width;
  elements.tile_w.value=100;
  width.value='200 mm';
  c.tcParseNativeLength(width,false);
  runTimers();
  width.value='100 mm';
  c.tcParseNativeLength(width,false);
  responses.shift().resolve({ok:true,mm:200,text:'200 mm'});
  await Promise.resolve();
  assert.equal(Number(elements.tile_w.value),100,'an obsolete response cannot undo the user’s reversion');
  assert(ready,'returning to the previous value clears the pending validation state');
  assert.equal(width.hasAttribute('aria-invalid'),false);

  const calls=[];
  c.document.activeElement=null;
  c.validationErrors=()=>[];
  c.buildPayload=()=>({tile_w:Number(elements.tile_w.value)});
  c.stopPreview=()=>{};
  c.rubyCall=(...args)=>calls.push(args);
  width.value='200 mm';
  c.tcParseNativeLength(width,true);
  c.closeDialog();
  assert.deepEqual(calls,[],'close waits for an outstanding length input');
  const settled=c.tcPendingLengths();
  runTimers();
  responses.shift().resolve({ok:true,mm:200,text:'200 mm'});
  await settled;
  await new Promise(resolve=>setImmediate(resolve));
  assert.deepEqual(calls,[['persist','{"tile_w":200}'],['close_dialog']]);
  console.log('Native length verification passed (recess refresh, stale parse and close persistence).');
}
verifyNativeLengths().catch(error=>{console.error(error);process.exitCode=1;});
