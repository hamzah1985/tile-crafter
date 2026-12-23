#!/usr/bin/env node
'use strict';
// Custom tile dialog behaviour: state handling, payload, builder markup and the
// schematic, run without a browser (same approach as verify_inspector.js).
//   node scripts/verify_custom_tile_ui.js
const assert=require('assert'),fs=require('fs'),vm=require('vm'),path=require('path');
const dir=path.join(__dirname,'../tile_crafter'),html=fs.readFileSync(path.join(dir,'dialog.html'),'utf8'),source=fs.readFileSync(path.join(dir,'redesign.js'),'utf8');
function fn(name){const a=source.indexOf('function '+name+'('),b=source.indexOf('\nfunction ',a+1);assert(a>=0&&b>a,name);return source.slice(a,b);}
const elements={};
for(const tag of html.match(/<input\b[^>]*>/g)||[]){
  const attr=n=>(tag.match(new RegExp('\\b'+n+'="([^"]*)"'))||[])[1],id=attr('id');
  if(id)elements[id]={id,value:attr('value')||'',checked:/\bchecked\b/.test(tag),min:attr('min'),max:attr('max'),step:attr('step'),type:attr('type')};
}
for(const tag of html.match(/<select\b[^>]*>/g)||[]){const m=tag.match(/\bid="([^"]*)"/);if(m)elements[m[1]]={id:m[1],value:'',checked:false};}
const toasts=[];
const c=vm.createContext({document:{addEventListener(){},querySelectorAll(){return[];},getElementById(id){return elements[id];}},setTimeout(){},clearTimeout(){},Event:function(){}});
c.window=c;c.addEventListener=()=>{};
vm.runInContext(html.match(/<script>([\s\S]*?)<\/script>/)[1],c);
vm.runInContext(fs.readFileSync(path.join(dir,'custom-tile.js'),'utf8'),c);
const vars=source.slice(source.indexOf('var TC_SHAPES=['),source.indexOf('function tcCustomDef('));
const names=['tc$','tcEsc','tcLegacy','tcNum','tcBool','tcBindValue','tcSetBinding','tcIsCurb','tcIsJointed','tcCustomDef','tcCustomValue','tcSetCustom','tcCustomOutlinePath','tcCustomHtml','tcDrawCustom','tcUnit','tcNumBox','tcRange','tcSegment','tcAction','tcIsLength','tcLengthMm','tcLengthKey'];
vm.runInContext(vars+names.map(fn).join('\n'),c);
Object.assign(c,{afterChange(){c.changes=(c.changes||0)+1;},tcDraw(){},tcSampleSync(){},tcRenderSettings(){},tcSyncToast(t){toasts.push(t);},tcLengthCache:{},tcInvalidCompactFields:{}});
let checks=0;const ok=(label,cond)=>{assert(cond,label);checks++;};

// --- Definition handling ---------------------------------------------------
const clean=c.customTileFrom({shape:'blob',round:5,nest:-1,facing:'x',axis:'columns',points:[[0,0],[1,2],[0.5,0.5]]});
ok('an unknown shape falls back to the capsule',clean.shape==='capsule');
ok('numbers clamp to 0..1',clean.round===1&&clean.nest===0);
ok('an unknown facing falls back, a valid axis is kept',clean.facing==='up'&&clean.axis==='columns');
ok('points clamp into the unit box',clean.points.length===3&&clean.points[1][1]===1);
ok('a polygon without an outline falls back',c.customTileFrom({shape:'polygon',points:[]}).shape==='capsule');
ok('garbage input yields the default',c.customTileFrom('nope').shape==='capsule'&&c.customTileFrom(null).nest===1);
ok('too many points are cut off',c.customTileFrom({shape:'polygon',points:Array.from({length:80},(_,i)=>[i/80,0.5])}).points.length<=48);

// --- Binding ---------------------------------------------------------------
c.S.mode='tile';c.S.layout='tile_custom';c.S.customTile=c.customTileFrom(null);
ok('interlock reads back as a percentage',c.tcBindValue('custom_nest')===100);
c.tcSetBinding('custom_nest',40,'range');
ok('setting interlock stores a fraction',c.S.customTile.nest===0.4&&c.changes>0);
c.tcSetBinding('custom_shape','arch','segment');
ok('picking a shape applies its roundness default',c.S.customTile.shape==='arch'&&c.S.customTile.round===1);
c.tcSetBinding('custom_round',50,'range');
ok('roundness is adjustable',c.S.customTile.round===0.5);
c.tcSetBinding('custom_facing','alternate','segment');c.tcSetBinding('custom_axis','columns','segment');
ok('facing and stagger direction are stored',c.S.customTile.facing==='alternate'&&c.S.customTile.axis==='columns');
c.tcSetBinding('custom_facing','sideways','segment');c.tcSetBinding('custom_shape','blob','segment');
ok('invalid values are ignored',c.S.customTile.facing==='alternate'&&c.S.customTile.shape==='arch');
c.tcSetBinding('custom_shape','polygon','segment');
ok('"From model" needs a captured outline first',c.S.customTile.shape==='arch'&&/Select a face/.test(toasts[toasts.length-1]));
c.S.customTile.points=[[0,0],[1,0],[1,1],[0,1],[0.5,0.5]];c.tcSetBinding('custom_shape','polygon','segment');
ok('"From model" is available once an outline exists',c.S.customTile.shape==='polygon');

// --- Payload ---------------------------------------------------------------
elements.tile_w.value='76';elements.tile_h.value='305';
const payload=c.buildPayload();
ok('the payload carries the custom tile',payload.custom_tile&&payload.custom_tile.shape==='polygon'&&payload.custom_tile.facing==='alternate'&&payload.custom_tile.points.length===5);
ok('the payload survives JSON',JSON.parse(JSON.stringify(payload)).custom_tile.axis==='columns');

// --- Markup ----------------------------------------------------------------
c.S.customTile=c.customTileFrom({shape:'arch',round:1,nest:1,facing:'up',axis:'rows',points:[]});c.S.offset_ratio=.5;c.S.unit='mm';c.S.mmFactor=1;
const markup=c.tcCustomHtml();
const ids=Array.from(markup.matchAll(/\bid="([^"]+)"/g),m=>m[1]);
ok('no duplicate ids',new Set(ids).size===ids.length);
ok('all nine shapes are offered',(markup.match(/data-segment-bind="custom_shape"/g)||[]).length===9);
ok('the chosen shape is marked',/active" data-segment-bind="custom_shape" data-segment-value="arch" aria-pressed="true"/.test(markup));
ok('arches offer a facing choice',markup.includes('data-segment-bind="custom_facing"'));
ok('arches offer an arch height',markup.includes('Arch height'));
ok('interlock and stagger are offered',markup.includes('data-range-bind="custom_nest"')&&markup.includes('data-range-bind="offset_ratio"'));
ok('the face capture action is present',markup.includes('data-action="custom-capture"'));
c.S.customTile=c.customTileFrom({shape:'rectangle'});
const flat=c.tcCustomHtml();
ok('a rectangle has no roundness or facing control',!flat.includes('data-range-bind="custom_round"')&&!flat.includes('custom_facing'));
c.S.customTile=c.customTileFrom({shape:'polygon',points:[[0,0],[1,0.2],[0.8,1]]});
ok('a captured shape draws its own icon',/data-segment-value="polygon"[^>]*><svg viewBox="0 0 60 40" aria-hidden="true"><path d="M16\.0 36\.0L44\.0 29\.6L38\.4 4\.0Z"/.test(c.tcCustomHtml()));
c.S.customTile=c.customTileFrom({shape:'columns-bogus'});
c.S.customTile.axis='columns';
ok('column mode renames the stagger control',c.tcCustomHtml().includes('Column stagger'));

// --- Schematic -------------------------------------------------------------
for(const [shape,w,h] of [['capsule',76,305],['hexagon',152,152],['arch',50,90],['rectangle',12,600]]){
  c.S.customTile=c.customTileFrom({shape});
  let fills=0,scales=[];
  const g={save(){},restore(){},scale(a,b){scales.push([a,b]);},beginPath(){},moveTo(){},lineTo(){},closePath(){},fill(){fills++;},set fillStyle(v){}};
  c.tcDrawCustom(g,{tile_w:w,tile_h:h,grout:3,stagger:50},()=>'#abc');
  ok('the schematic draws '+shape+' tiles',fills>8&&fills<4000&&scales[0][0]>0);
}
console.log('Custom tile dialog verification passed ('+checks+' checks).');
