// Created by Василий Маслов on 29.10.2026.
import {strict as assert} from 'node:assert';
import {test} from 'node:test';
import {PanelFeedback,PanelTaskFeedback} from './panel-feedback.ts';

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

test('success only clears the failure captured before an action starts',()=>{
 const feedback=new PanelFeedback();
 feedback.set('First failure','action','same');
 const previous=feedback.currentFailure();
 feedback.set('Independent error arrived','action','same');
 feedback.clear(previous);
 assert.equal(feedback.message(),'Independent error arrived');
 feedback.clear(feedback.currentFailure());
 assert.equal(feedback.message(),'');
});
test('task feedback is scoped and ignores already delivered events on subsequent polls',()=>{
 const status=new PanelTaskFeedback(),t=key=>key;
 const item={id:'notice',taskID:'task',title:'panel.feedback.completed',body:'Build'};
 status.accept('one',[item],[],t);assert.equal(status.message(),'panel.feedback.completed · Build');
 status.accept('one',[],[],t);assert.equal(status.message(),'panel.feedback.completed · Build');
 status.accept('two',[],[],t);assert.equal(status.message(),'');
});
test('older snapshots seed task statuses and clear input when work resumes',()=>{
 const status=new PanelTaskFeedback(),t=key=>key;
 const item={id:'task',status:'running',title:'Bootstrap'};
 status.accept('scope',undefined,[item],t);assert.equal(status.message(),'');
 status.accept('scope',undefined,[{...item,needsInput:true}],t);assert.equal(status.message(),'panel.feedback.input · Bootstrap');
 status.accept('scope',undefined,[item],t);assert.equal(status.message(),'');
 status.accept('scope',undefined,[{...item,status:'FAILURE'}],t);assert.equal(status.message(),'panel.feedback.failed · Bootstrap');
});
