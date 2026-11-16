// Created by Василий Маслов on 29.10.2026.
import {strict as assert} from 'node:assert';
import {test} from 'node:test';
import {PanelFeedback} from './panel-feedback.ts';

test('an update rejection expires on release or restart, including unchanged revision snapshots',()=>{
 const feedback=new PanelFeedback(),original={instanceID:'old',updateReserved:true};
 feedback.set('Updating','updating','checkout',original);
 feedback.accept('checkout',original);assert.equal(feedback.message(),'Updating');
 assert.equal(feedback.message(true),'');
 feedback.accept('checkout',{...original,updateReserved:false});assert.equal(feedback.message(),'');
 feedback.set('Updating','updating','checkout',original);
 feedback.accept('checkout',{instanceID:'new',updateReserved:true});assert.equal(feedback.message(),'');
});
test('ordinary failures survive unrelated polling until dismissed or their context changes',()=>{
 const feedback=new PanelFeedback();feedback.set('Action failed','action','checkout');
 feedback.accept('checkout',{instanceID:'one',updateReserved:false});assert.equal(feedback.message(),'Action failed');
 feedback.accept('checkout',{instanceID:'two',updateReserved:false});assert.equal(feedback.message(),'Action failed');
 feedback.clear();assert.equal(feedback.message(),'');
 feedback.set('Previous checkout','action','checkout');feedback.accept('another');assert.equal(feedback.message(),'');
});
test('older native versions cannot retain an update rejection indefinitely',()=>{
 const feedback=new PanelFeedback();feedback.set('Updating','updating','checkout');
 feedback.accept('checkout');assert.equal(feedback.message(),'');
});
