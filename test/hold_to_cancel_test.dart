import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muse/hold_to_cancel.dart';

void main(){
  testWidgets('tap and early release never cancel; continuous three second hold cancels once',(tester)async{
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    var calls=0;
    await tester.pumpWidget(MaterialApp(home:Scaffold(body:Center(child:HoldToCancel(enabled:true,label:'长按 3 秒取消创作',onCancel:()=>calls++)))));
    final target=find.byType(HoldToCancel);
    await tester.tap(target);await tester.pump(const Duration(seconds:6));expect(calls,0);
    final early=await tester.startGesture(tester.getCenter(target));
    await tester.pump();await tester.pump(const Duration(seconds:2));await early.up();await tester.pump(const Duration(seconds:2));expect(calls,0);
    final full=await tester.startGesture(tester.getCenter(target));await tester.pump();await tester.pump(const Duration(milliseconds:2999));expect(calls,0);await tester.pump(const Duration(milliseconds:1));expect(calls,1);
    await full.up();await tester.pump(const Duration(seconds:5));expect(calls,1);
  });
  testWidgets('drag away cancels hold',(tester)async{
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    var calls=0;
    await tester.pumpWidget(MaterialApp(home:Scaffold(body:Center(child:HoldToCancel(enabled:true,label:'长按 3 秒取消创作',onCancel:()=>calls++)))));
    final g=await tester.startGesture(tester.getCenter(find.byType(HoldToCancel)));await tester.pump();await tester.pump(const Duration(seconds:2));await g.moveBy(const Offset(100,0));await tester.pump(const Duration(seconds:5));expect(calls,0);await g.up();
  });
  testWidgets('backgrounding interrupts hold and reduced motion cannot shorten it',(tester)async{
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    var calls=0;
    await tester.pumpWidget(MaterialApp(home:MediaQuery(data:const MediaQueryData(disableAnimations:true),child:Scaffold(body:Center(child:HoldToCancel(enabled:true,label:'长按 3 秒取消创作',onCancel:()=>calls++))))));
    final target=find.byType(HoldToCancel);
    final first=await tester.startGesture(tester.getCenter(target));
    await tester.pump(const Duration(seconds:2));expect(calls,0);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump(const Duration(seconds:5));expect(calls,0);
    await first.up();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    final second=await tester.startGesture(tester.getCenter(target));
    await tester.pump(const Duration(milliseconds:2999));expect(calls,0);
    await tester.pump(const Duration(milliseconds:1));expect(calls,1);
    await second.up();
  });
}
