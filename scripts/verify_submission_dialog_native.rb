# Run after verify_submission_native.rb in the live host. Uses the existing
# JSON bridge, restores the original profile, and creates no model geometry.
tc = BogdanDemchenko::TileCrafter
tc.show_dialog unless tc.instance_variable_get(:@dialog)
dialog = tc.instance_variable_get(:@dialog)
saved_settings = tc.settings.dup
result_path = File.expand_path("../output/submission-dialog-native-results.json", __dir__)
dialog.execute_script(<<~JS)
Bridge.on('submission_field_test',function(){return new Promise(function(resolve){
  var field=document.getElementById('tc-f-tile_w'),original=field.value,originalNumber=Number(document.getElementById('tile_w').value),result={};
  field.focus();field.value='1 1/2"';field.dispatchEvent(new Event('input',{bubbles:true}));
  setTimeout(function(){
    result.fraction=Number(document.getElementById('tile_w').value);
    result.expected=38.1*(S.mmFactor||1);
    result.fractionValid=tcCompactInputErrors().length===0;
    field.value='';field.dispatchEvent(new Event('input',{bubbles:true}));
    setTimeout(function(){
      result.blankBlocked=tcCompactInputErrors().some(function(e){return e.id==='tile_w';});
      result.blankPreservesValue=Number(document.getElementById('tile_w').value)===result.fraction;
      field.value=original;field.dispatchEvent(new Event('input',{bubbles:true}));field.dispatchEvent(new Event('change',{bubbles:true}));field.blur();
      setTimeout(function(){
        result.restored=Math.abs(Number(document.getElementById('tile_w').value)-originalNumber)<1e-8;
        result.errors=tcCompactInputErrors();resolve(result);
      },450);
    },250);
  },450);
});});
JS
tc.instance_variable_get(:@bridge).get("submission_field_test").on_done do |result|
  tc.settings.replace(saved_settings)
  tc.send(:save_settings)
  tc.instance_variable_get(:@send_init).call
  result["ok"] = result["fractionValid"] && result["blankBlocked"] && result["blankPreservesValue"] && result["restored"] && result["errors"].empty? && (result["fraction"] - result["expected"]).abs < 1e-8
  File.write(result_path, JSON.pretty_generate(result))
end.on_error do |error|
  tc.settings.replace(saved_settings)
  tc.send(:save_settings)
  File.write(result_path, JSON.generate({ ok: false, error: error.to_s }))
end
true
