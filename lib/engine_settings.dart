import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'ace_api.dart';

const _purple=Color(0xff7546cb);
const _ink=Color(0xff40236f);
const _muted=Color(0xff8063a8);
const _pale=Color(0xfff7f4fc);

String engineName(String id){
  if(id=='off')return '关闭歌词引擎';
  if(id=='acestep-v15-turbo')return 'ACE-Step 1.5 Turbo';
  if(id=='acestep-v15-sft')return 'ACE-Step 1.5 SFT';
  if(id=='acestep-v15-base')return 'ACE-Step 1.5 Base';
  if(id.startsWith('acestep-5Hz-lm-'))return 'ACE-Step LM ${id.split('-').last}';
  if(id.toLowerCase().startsWith('gguf:qwen2.5-1.5b-instruct-q4_k_m'))return 'Qwen 2.5 · 1.5B';
  if(id.startsWith('gguf:'))return id.substring(5).replaceFirst(RegExp(r'\.gguf$'),'');
  return id;
}
String engineDetail(String id){
  if(id=='off')return '只使用手动输入的歌词';
  if(id=='acestep-v15-turbo')return '快速音乐生成 · 默认 8 步';
  if(id=='acestep-v15-sft'||id=='acestep-v15-base')return '音乐生成模型 · 推理步数按实际模型设置';
  if(id.toLowerCase().startsWith('gguf:qwen2.5-1.5b-instruct-q4_k_m'))return '独立中文歌词 · Q4_K_M 量化 · CPU';
  if(id.startsWith('gguf:'))return '独立文本推理 · llama.cpp · CPU';
  if(id.startsWith('acestep-5Hz-lm-'))return 'ACE-Step 原生歌词模型 · PyTorch';
  return '已识别的模型';
}
String _device(String v)=>switch(v){'auto'=>'自动选择','cpu'=>'CPU','cuda'=>'CUDA GPU',_=>v};
String _dtype(String v)=>switch(v){'auto'=>'自动选择','float32'=>'Float32','float16'=>'Float16','bfloat16'=>'BFloat16',_=>v};
String _format(String v)=>v=='wav'?'WAV 无损':v=='mp3'?'MP3 压缩':v;

class EngineSettingsPage extends StatefulWidget{
  final AceApi api;
  final Map<String,dynamic> initial;
  const EngineSettingsPage({super.key,required this.api,required this.initial});
  @override State<EngineSettingsPage> createState()=>_EngineSettingsPageState();
}
class _EngineSettingsPageState extends State<EngineSettingsPage>{
  late Map<String,dynamic> data;
  late Map<String,dynamic> cfg;
  late Map<String,dynamic> saved;
  Map<String,dynamic>? health,stats;
  bool saving=false,refreshing=false,statusError=false;
  String message='';
  bool get busy=>data['busy']==true;
  bool get locked=>busy||saving||refreshing;
  bool get dirty=>cfg.entries.any((e)=>saved[e.key]!=e.value);
  String value(String key)=>cfg[key]?.toString()??'';
  List<String> models(String key)=>List<String>.from((data[key] as List?)??const []);
  @override void initState(){
    super.initState();
    data=Map<String,dynamic>.from(widget.initial);
    saved=Map<String,dynamic>.from(data['config'] as Map);
    cfg=Map<String,dynamic>.of(saved);
    refreshStatus();
  }
  Future<void> refreshStatus()async{
    try{
      final h=await widget.api.engineHealth();
      final s=await widget.api.engineStats();
      if(mounted)setState((){health=h;stats=s;statusError=false;});
    }catch(_){if(mounted)setState(()=>statusError=true);}
  }
  Future<void> refresh()async{
    if(refreshing||saving)return;
    setState(()=>refreshing=true);
    try{
      final next=await widget.api.readConfig();
      if(!mounted)return;
      final preserve=dirty;
      setState((){
        data=next;
        saved=Map<String,dynamic>.from(next['config'] as Map);
        if(!preserve)cfg=Map<String,dynamic>.of(saved);
      });
      await refreshStatus();
    }catch(e){if(mounted)setState(()=>message='刷新失败：$e');}
    finally{if(mounted)setState(()=>refreshing=false);}
  }
  Future<void> save()async{
    if(locked||!dirty)return;
    setState((){saving=true;message='';});
    try{
      await widget.api.saveConfig(cfg);
      if(!mounted)return;
      setState((){
        saved=Map<String,dynamic>.of(cfg);
        message='配置已保存；新任务开始时才会加载对应模型。';
      });
      try{
        final result=await widget.api.readConfig();
        if(mounted)setState((){data=result;saved=Map<String,dynamic>.from(result['config'] as Map);cfg=Map<String,dynamic>.of(saved);});
      }catch(_){}
      await refreshStatus();
    }catch(e){if(mounted)setState(()=>message='保存失败：$e（原配置未被本页面覆盖，请刷新确认）');}
    finally{if(mounted)setState(()=>saving=false);}
  }
  Future<void> choose(String title,String key,List<String> values,String Function(String) label,{String Function(String)? detail})async{
    if(locked)return;
    final current=value(key);
    final result=await Navigator.push<String>(context,MaterialPageRoute(builder:(_)=>_ChoicePage(
      title:title,current:current,values:<String>{current,...values}.where((v)=>v.isNotEmpty).toList(),
      label:label,detail:detail,available:values)));
    if(result!=null&&mounted&&!locked)setState(()=>cfg[key]=result);
  }
  Future<void> number(String title,String key,String desc)async{
    if(locked)return;
    var text=value(key);
    final form=GlobalKey<FormState>();
    final result=await showDialog<int>(context:context,builder:(ctx)=>AlertDialog(title:Text(title),
      content:Form(key:form,child:Column(mainAxisSize:MainAxisSize.min,children:[
        Text(desc,style:const TextStyle(fontSize:13,color:_muted)),
        const SizedBox(height:14),
        TextFormField(initialValue:text,autofocus:true,keyboardType:TextInputType.number,
          inputFormatters:[FilteringTextInputFormatter.digitsOnly,LengthLimitingTextInputFormatter(3)],
          onChanged:(v)=>text=v,validator:(v){final n=int.tryParse(v??'');return n==null||n<1||n>100?'请输入 1–100 的整数':null;},
          decoration:const InputDecoration(labelText:'数值（1–100）'))
      ])),actions:[TextButton(onPressed:()=>Navigator.pop(ctx),child:const Text('取消')),FilledButton(onPressed:(){if(form.currentState!.validate())Navigator.pop(ctx,int.parse(text));},child:const Text('确定'))]));
    if(result!=null&&mounted&&!locked)setState(()=>cfg[key]=result);
  }
  String get preset{
    if(value('device')=='cpu'&&value('dtype')=='float32'&&cfg['offload']!=true&&cfg['dit_offload']!=true)return '低配置 CPU';
    if(value('device')=='cuda'&&value('dtype')=='float16'&&cfg['offload']!=true&&cfg['dit_offload']!=true)return '高性能 GPU';
    return '自定义';
  }
  Future<void> presets()async{
    if(locked)return;
    final result=await Navigator.push<String>(context,MaterialPageRoute(builder:(_)=>_ChoicePage(title:'运行方案',current:preset,
      values:const ['低配置 CPU','高性能 GPU','自定义'],available:const ['低配置 CPU','高性能 GPU','自定义'],label:(v)=>v,
      detail:(v)=>switch(v){'低配置 CPU'=>'CPU · Float32 · 关闭模型卸载','高性能 GPU'=>'CUDA · Float16 · 需要兼容 GPU 和足够显存',_=>'保留当前设置，逐项调整'})));
    if(!mounted||locked||result==null||result=='自定义')return;
    if(result=='高性能 GPU'){
      final yes=await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(title:const Text('使用 GPU 配置？'),content:const Text('需要可用 CUDA 显卡与足够显存。本操作不检查硬件能力；独立 GGUF 歌词仍使用 CPU。'),actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('取消')),FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:const Text('应用'))]));
      if(yes!=true||!mounted)return;
    }
    setState((){cfg['device']=result=='低配置 CPU'?'cpu':'cuda';cfg['dtype']=result=='低配置 CPU'?'float32':'float16';cfg['offload']=false;cfg['dit_offload']=false;});
  }
  Widget group(String label,List<Widget> children)=>_Group(label:label,children:children);
  Widget row(String title,String detail,VoidCallback? action,{String? subtitle,IconData? icon})=>ListTile(
    contentPadding:const EdgeInsets.symmetric(horizontal:16,vertical:3),
    leading:icon==null?null:Container(width:42,height:42,decoration:BoxDecoration(color:const Color(0xffede5f7),borderRadius:BorderRadius.circular(13)),child:Icon(icon,color:_purple)),
    title:Text(title,style:const TextStyle(fontSize:15,fontWeight:FontWeight.w600,color:_ink)),
    subtitle:subtitle==null?null:Text(subtitle,style:const TextStyle(fontSize:12,color:_muted)),
    trailing:Row(mainAxisSize:MainAxisSize.min,children:[
      if(detail.isNotEmpty)ConstrainedBox(constraints:const BoxConstraints(maxWidth:118),child:Text(detail,overflow:TextOverflow.ellipsis,style:const TextStyle(color:_muted,fontSize:13))),
      if(action!=null)const Padding(padding:EdgeInsets.only(left:4),child:Icon(Icons.chevron_right,color:_muted,size:20)),
    ]),onTap:action);
  Widget statusCard(){
    final counts=stats?['jobs'];
    final online=health!=null&&!statusError;
    return group('服务器状态',[
      Padding(padding:const EdgeInsets.all(16),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
        Row(children:[Icon(online?Icons.check_circle_outline:Icons.info_outline,color:online?const Color(0xff32835d):_muted),const SizedBox(width:8),
          Expanded(child:Text(online?'服务运行中':statusError?'运行状态获取失败':'正在读取状态',style:const TextStyle(fontWeight:FontWeight.w600))),
          Text(busy?'任务执行中':'${data['queued']??0} 个排队',style:const TextStyle(fontSize:12,color:_muted))]),
        const SizedBox(height:12),
        Row(children:[Expanded(child:_StatusCell(label:'音乐引擎',value:online?(health!['models_initialized']==true?'已加载':'未加载'):'未知')),
          Expanded(child:_StatusCell(label:'歌词引擎',value:online?(health!['llm_initialized']==true?'已加载':'未加载'):'未知')),
          Expanded(child:_StatusCell(label:'运行任务',value:counts is Map&&!statusError?(counts['running']??0).toString():'—'))]),
        const SizedBox(height:10),const Text('模型按任务类型加载；已保存配置不等于当前实际加载模型。',style:TextStyle(fontSize:12,color:_muted,height:1.4)),
      ]))
    ]);
  }
  @override Widget build(BuildContext context)=>Scaffold(
    backgroundColor:_pale,
    appBar:AppBar(backgroundColor:_pale,title:const Text('引擎管理'),actions:[IconButton(onPressed:refreshing||saving?null:refresh,tooltip:'刷新状态',icon:const Icon(Icons.refresh))]),
    body:SafeArea(child:ListView(padding:const EdgeInsets.fromLTRB(20,8,20,20),children:[
      statusCard(),
      if(busy)const Padding(padding:EdgeInsets.only(bottom:12),child:Text('服务器正在处理任务，配置暂不可修改。',style:TextStyle(color:_muted))),
      if((data['notice']??'').toString().isNotEmpty)Padding(padding:const EdgeInsets.only(bottom:12),child:Text(data['notice'].toString(),style:const TextStyle(color:Colors.deepOrange))),
      group('音乐引擎',[
        row(engineName(value('music_model')),'',locked?null:()=>choose('音乐模型','music_model',models('music_models'),engineName,detail:engineDetail),subtitle:engineDetail(value('music_model')),icon:Icons.graphic_eq),
        row('推理步数','${value('steps')} 步',locked?null:()=>number('推理步数','steps','Turbo 通常使用 8 步；其他模型请依据实际模型要求。')),
        row('音频格式',_format(value('audio_format')),locked?null:()=>choose('音频格式','audio_format',const ['wav','mp3'],_format,detail:(v)=>v=='mp3'?'需要服务端 FFmpeg':'原生无损音频'))
      ]),
      group('歌词引擎',[
        row(engineName(value('lyrics_model')),'',locked?null:()=>choose('歌词模型','lyrics_model',models('lyrics_models'),engineName,detail:engineDetail),subtitle:engineDetail(value('lyrics_model')),icon:Icons.edit_note),
        const Padding(padding:EdgeInsets.fromLTRB(16,6,16,13),child:Text('仅列出服务器识别的已安装模型；GGUF 独立歌词引擎使用 CPU。',style:TextStyle(fontSize:12,color:_muted,height:1.4)))
      ]),
      group('运行配置',[
        row('运行方案',preset,locked?null:presets),
        row('音乐推理设备',_device(value('device')),locked?null:()=>choose('推理设备','device',const ['auto','cpu','cuda'],_device)),
        row('音乐计算精度',_dtype(value('dtype')),locked?null:()=>choose('计算精度','dtype',const ['auto','float32','float16','bfloat16'],_dtype)),
        row('最大排队任务',value('queue_limit'),locked?null:()=>number('最大排队任务','queue_limit','服务端待执行任务数量上限，不代表同时推理的数量。')),
        row('高级推理参数','',locked?null:()async{
          final result=await Navigator.push<Map<String,dynamic>>(context,MaterialPageRoute(builder:(_)=>_AdvancedPage(initial:cfg)));
          if(result!=null&&mounted&&!locked)setState(()=>cfg.addAll(result));
        },subtitle:'模型卸载与内存配置')
      ]),
      if(message.isNotEmpty)Padding(padding:const EdgeInsets.only(bottom:12),child:Text(message,style:const TextStyle(color:_muted,fontSize:13,height:1.5))),
      if(dirty)const Text('有尚未保存的修改。',style:TextStyle(color:_muted,fontSize:12)),
    ])),
    bottomNavigationBar:SafeArea(top:false,child:Padding(padding:const EdgeInsets.fromLTRB(20,6,20,12),child:SizedBox(height:50,child:FilledButton(
      onPressed:locked||!dirty?null:save,child:Text(saving?'正在保存…':dirty?'应用配置':'配置已保存',style:const TextStyle(fontSize:16,fontWeight:FontWeight.w600)))))));
}
class _StatusCell extends StatelessWidget{
  final String label,value;
  const _StatusCell({required this.label,required this.value});
  @override Widget build(BuildContext context)=>Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
    Text(label,style:const TextStyle(color:_muted,fontSize:12)),const SizedBox(height:4),
    Text(value,style:const TextStyle(color:_ink,fontWeight:FontWeight.w600,fontSize:15))
  ]);
}
class _Group extends StatelessWidget{
  final String label;
  final List<Widget> children;
  const _Group({required this.label,required this.children});
  @override Widget build(BuildContext context)=>Padding(padding:const EdgeInsets.only(bottom:20),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
    Padding(padding:const EdgeInsets.only(left:4,bottom:8),child:Text(label,style:const TextStyle(fontSize:13,color:_muted,fontWeight:FontWeight.w600))),
    Card(margin:EdgeInsets.zero,shape:RoundedRectangleBorder(borderRadius:BorderRadius.circular(18)),color:Colors.white,child:Column(children:[
      for(var i=0;i<children.length;i++)...[if(i>0)const Divider(height:1,indent:16,endIndent:16),children[i]]
    ]))
  ]));
}
class _ChoicePage extends StatelessWidget{
  final String title,current;
  final List<String> values,available;
  final String Function(String) label;
  final String Function(String)? detail;
  const _ChoicePage({required this.title,required this.current,required this.values,required this.available,required this.label,this.detail});
  @override Widget build(BuildContext context)=>Scaffold(backgroundColor:_pale,appBar:AppBar(backgroundColor:_pale,title:Text(title)),
    body:SafeArea(child:ListView(padding:const EdgeInsets.all(20),children:[
      _Group(label:'选择一项',children:[for(final v in values)ListTile(
        contentPadding:const EdgeInsets.symmetric(horizontal:16,vertical:7),
        enabled:available.contains(v),title:Text(label(v),style:const TextStyle(fontWeight:FontWeight.w600,color:_ink)),
        subtitle:detail==null?null:Text('${detail!(v)}${available.contains(v)?'':' · 当前配置，服务器未列出'}',style:const TextStyle(color:_muted,fontSize:12)),
        trailing:Icon(v==current?Icons.check_circle:Icons.radio_button_unchecked,color:v==current?_purple:_muted),
        onTap:available.contains(v)?()=>Navigator.pop(context,v):null
      )])
    ])));
}
class _AdvancedPage extends StatefulWidget{
  final Map<String,dynamic> initial;
  const _AdvancedPage({required this.initial});
  @override State<_AdvancedPage> createState()=>_AdvancedPageState();
}
class _AdvancedPageState extends State<_AdvancedPage>{
  late bool offload=widget.initial['offload']==true;
  late bool dit=widget.initial['dit_offload']==true;
  @override Widget build(BuildContext context)=>Scaffold(backgroundColor:_pale,appBar:AppBar(backgroundColor:_pale,title:const Text('高级推理参数')),
    body:SafeArea(child:ListView(padding:const EdgeInsets.all(20),children:[
      _Group(label:'模型卸载',children:[
        SwitchListTile(title:const Text('CPU Offload'),subtitle:const Text('将部分模型移至 CPU，可能降低显存占用但影响速度。'),value:offload,onChanged:(v)=>setState(()=>offload=v)),
        SwitchListTile(title:const Text('DiT Offload'),subtitle:const Text('DiT 卸载策略；纯 CPU 运行通常无需启用。'),value:dit,onChanged:(v)=>setState(()=>dit=v))
      ]),
      const Text('参数是否有效取决于已安装的音乐引擎及运行设备。独立 GGUF 歌词推理不受这两项控制。',style:TextStyle(color:_muted,fontSize:13,height:1.5))
    ])),
    bottomNavigationBar:SafeArea(top:false,child:Padding(padding:const EdgeInsets.all(20),child:FilledButton(
      onPressed:()=>Navigator.pop(context,{'offload':offload,'dit_offload':dit}),child:const Text('完成')))));
}
