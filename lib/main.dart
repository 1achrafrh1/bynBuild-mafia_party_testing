
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:qr_flutter/qr_flutter.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

extension SafeFirst<T> on Iterable<T> { T? get firstOrNull { final it = iterator; return it.moveNext() ? it.current : null; } }

const bg = Color(0xFF090D18), panel = Color(0xFF151D2D), gold = Color(0xFFE7B85C);
const muted = Color(0xFF9AA6BA);
void main() => runApp(const MafiaApp());

class MafiaApp extends StatelessWidget {
  const MafiaApp({super.key});
  @override Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false, title: 'ليلة المافيا',
    theme: ThemeData.dark(useMaterial3: true).copyWith(
      scaffoldBackgroundColor: bg, colorScheme: const ColorScheme.dark(primary: gold, surface: panel),
      appBarTheme: const AppBarTheme(backgroundColor: bg, foregroundColor: Colors.white),
      inputDecorationTheme: InputDecorationTheme(filled: true, fillColor: panel,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none)),
    ), home: const HomePage());
}

class P {
  String id, name, role;
  bool alive;
  P(this.id, this.name, this.role, {this.alive = true});
  Map<String,dynamic> json() => {'id':id,'name':name,'role':role,'alive':alive};
}

class GameServer {
  HttpServer? server;
  final List<P> players = [];
  final Map<String,String> tokens = {};
  final Map<String,String> actions = {};
  final Map<String,String> investigations = {};
  final List<String> history = [];
  String phase = 'lobby', message = 'في انتظار اللاعبين';
  String? lastDead, lastSaved;
  String hostToken = _token();
  int mafiaCount = 1, doctorCount = 1, detectiveCount = 1;
  int playerLimit = 6;
  String? winner;
  static String _token() => List.generate(18, (_) => 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789'[Random.secure().nextInt(32)]).join();

  Future<String> start() async {
    server = await HttpServer.bind(InternetAddress.anyIPv4, 8765, shared: true);
    for (final i in List.generate(20, (i) => i + 1)) { tokens['slot$i'] = _token(); }
    final interfaces = await NetworkInterface.list(type: InternetAddressType.IPv4, includeLoopback: false);
    String? ip;
    for (final n in interfaces) {
      for (final a in n.addresses) {
        if (!a.isLoopback && a.address != '0.0.0.0') { ip = a.address; break; }
      }
      if (ip != null) break;
    }
    ip ??= '192.168.43.1';
    server!.listen(_handle);
    return ip;
  }

  Future<void> _handle(HttpRequest r) async {
    r.response.headers.set(HttpHeaders.contentTypeHeader, 'application/json; charset=utf-8');
    r.response.headers.set('Access-Control-Allow-Origin', '*');
    r.response.headers.set('Access-Control-Allow-Headers', 'Content-Type');
    r.response.headers.set('Access-Control-Allow-Methods', 'GET,POST,OPTIONS');
    if (r.method == 'OPTIONS') { r.response.statusCode=204; await r.response.close(); return; }
    if (r.method == 'GET' && (r.uri.path == '/web' || r.uri.path == '/')) {
      r.response.headers.set(HttpHeaders.contentTypeHeader, 'text/html; charset=utf-8');
      r.response.write(_webPlayerHtml); await r.response.close(); return;
    }
    Map<String,dynamic> body = {};
    if (r.method == 'POST') {
      try { body = jsonDecode(await utf8.decoder.bind(r).join()) as Map<String,dynamic>; } catch (_) {}
    }
    Map<String,dynamic> out = {'ok':false,'error':'طلب غير معروف'};
    final path = r.uri.path;
    if (path == '/join' && r.method == 'POST') {
      final slot = r.uri.queryParameters['slot'] ?? '';
      final name = (body['name'] ?? '').toString().trim();
      final token = tokens[slot];
      if (token == null || name.isEmpty) { out={'ok':false,'error':'بيانات الانضمام غير صحيحة'}; }
      else if (int.tryParse(slot.replaceFirst('slot','')) == null || int.parse(slot.replaceFirst('slot','')) > playerLimit) { out={'ok':false,'error':'الغرفة ممتلئة أو هذا المقعد غير متاح'}; }
      else if (players.any((p)=>p.id==slot)) { out={'ok':false,'error':'هذا المقعد محجوز بالفعل'}; }
      else if (phase != 'lobby') { out={'ok':false,'error':'اللعبة بدأت بالفعل'}; }
      else { players.add(P(slot,name,'')); out={'ok':true,'token':token,'name':name}; }
    } else if (path == '/web/join' && r.method == 'POST') {
      final name=(body['name']??'').toString().trim();
      final slotIndex=List.generate(playerLimit,(i)=>'slot${i+1}').firstWhere((id)=>!players.any((p)=>p.id==id),orElse:()=> '');
      if(name.isEmpty) out={'ok':false,'error':'دخل الاسم ديالك'};
      else if(phase!='lobby') out={'ok':false,'error':'اللعبة بدأت بالفعل'};
      else if(slotIndex.isEmpty) out={'ok':false,'error':'الغرفة عامرة'};
      else { players.add(P(slotIndex,name,'')); out={'ok':true,'token':tokens[slotIndex],'name':name}; }
    } else if (path == '/host/state' && r.uri.queryParameters['key']==hostToken) {
      out = {'ok':true,'phase':phase,'players':players.map((p)=>p.json()).toList(),
        'message':message,'lastDead':lastDead,'lastSaved':lastSaved,'winner':winner,'history':history,
        'mafia':mafiaCount,'doctor':doctorCount,'detective':detectiveCount,'playerLimit':playerLimit};
    } else if (path == '/player/state') {
      final p = _player(r.uri.queryParameters['key']);
      if (p != null) {
        out={'ok':true,'phase':phase,'player':{'id':p.id,'name':p.name,'role':p.role,'alive':p.alive},
          'message':message,'lastDead':lastDead,'winner':winner,
          'targets':players.where((x)=>x.alive && (x.id!=p.id || p.role=='طبيب')).map((x)=>{'id':x.id,'name':x.name}).toList(),
          'investigation':investigations[p.id],
          'investigationUsed':(actions[p.id]??'').startsWith('investigate:')};
      }
    } else if (path == '/host/start' && r.method=='POST' && body['key']==hostToken) {
      mafiaCount=(body['mafia'] as num?)?.toInt() ?? 1;
      doctorCount=(body['doctor'] as num?)?.toInt() ?? 1;
      detectiveCount=(body['detective'] as num?)?.toInt() ?? 1;
      playerLimit=(body['playerLimit'] as num?)?.toInt() ?? playerLimit;
      if (players.length != playerLimit) out={'ok':false,'error':'خاص يكون العدد المطلوب من اللاعبين متصلين'};
      else if (playerLimit<3 || playerLimit>20 || mafiaCount<1 || doctorCount<0 || detectiveCount<0 || mafiaCount+doctorCount+detectiveCount>playerLimit) out={'ok':false,'error':'توزيع الأدوار غير صالح'};
      else {
        final roles=<String>[...List.filled(mafiaCount,'مافيا'),...List.filled(doctorCount,'طبيب'),...List.filled(detectiveCount,'محقق')];
        roles.addAll(List.filled(playerLimit-roles.length,'مواطن'));
        roles.shuffle(Random.secure());
        for (var i=0;i<playerLimit;i++) { players[i].role=roles[i]; }
        phase='night'; message='حلّ الليل... كل لاعب ينفذ مهمته بسرية.'; actions.clear(); investigations.clear();
        out={'ok':true};
      }
    } else if (path == '/host/phase' && r.method=='POST' && body['key']==hostToken) {
      final cmd=body['command'];
      if (cmd=='endNight' && phase=='night') {
        final killVotes=actions.values.where((v)=>v.startsWith('kill:')).map((v)=>v.substring(5));
        final killCounts=<String,int>{}; for(final v in killVotes){killCounts[v]=(killCounts[v]??0)+1;}
        final maxKill=killCounts.values.isEmpty?0:killCounts.values.reduce(max);
        final killLeaders=killCounts.entries.where((e)=>e.value==maxKill).toList();
        final victim=killLeaders.length==1?killLeaders.first.key:null;
        final protected=actions.entries.where((e)=>e.value.startsWith('protect:')).map((e)=>e.value.substring(8)).toSet();
        lastDead=null; lastSaved=null;
        if (victim!=null && protected.contains(victim)) { lastSaved=players.where((p)=>p.id==victim).firstOrNull?.name; history.add('الليل: تمت حماية $lastSaved من القتل.'); }
        else if (victim!=null) {
          final dead=players.where((p)=>p.id==victim).firstOrNull;
          if (dead!=null && dead.alive) { dead.alive=false; lastDead=dead.name; history.add('الليل: تم إقصاء ${dead.name}.'); }
        }
        if(victim==null) history.add('الليل: لم يتم تسجيل هجوم ناجح.');
        actions.clear();
        _checkWinner();
        if (winner==null) { phase='day'; message=lastDead==null?'انتهى الليل، لم يتم إقصاء أي لاعب.': 'تم إقصاء $lastDead خلال الليل.'; }
        out={'ok':true};
      } else if (cmd=='endDay' && phase=='day') {
        final votes=actions.entries.where((e)=>e.value.startsWith('vote:')).map((e)=>e.value.substring(5)).toList();
        final counts=<String,int>{}; for(final v in votes){counts[v]=(counts[v]??0)+1;}
        final maxVotes=counts.values.isEmpty?0:counts.values.reduce(max);
        final winners=counts.entries.where((e)=>e.value==maxVotes).toList();
        lastDead=null;
        if (maxVotes>0 && winners.length==1) {
          final dead=players.where((p)=>p.id==winners.first.key).firstOrNull;
          if(dead!=null && dead.alive){dead.alive=false;lastDead=dead.name;history.add('النهار: صوّت اللاعبون لإقصاء ${dead.name}.');}
        }
        if(lastDead==null) history.add('النهار: تعادل أو لا توجد أصوات؛ لم يتم إقصاء أحد.');
        actions.clear(); investigations.clear(); _checkWinner();
        if(winner==null){phase='night';message=lastDead==null?'تعادل أو لا توجد أصوات. لم يتم إقصاء أحد.':'تم إقصاء $lastDead بالتصويت. حلّ الليل من جديد.';}
        out={'ok':true};
      } else {out={'ok':false,'error':'المرحلة الحالية لا تسمح بهذا الإجراء'};}
    } else if (path=='/player/action' && r.method=='POST') {
      final p=_player((body['key']??'').toString()); final action=(body['action']??'').toString(), target=(body['target']??'').toString();
      final t=players.where((x)=>x.id==target && x.alive).firstOrNull;
      if(p==null || !p.alive || t==null) out={'ok':false,'error':'الاختيار غير صالح'};
      else if(action=='kill' && phase=='night' && p.role=='مافيا'){
        actions[p.id]='kill:$target';out={'ok':true};
      } else if(action=='protect' && phase=='night' && p.role=='طبيب'){
        actions[p.id]='protect:$target';out={'ok':true};
      } else if(action=='investigate' && phase=='night' && p.role=='محقق' && !(actions[p.id]??'').startsWith('investigate:')){
        investigations[p.id]=t.role=='مافيا'?'نعم، هذا اللاعب من المافيا':'لا، هذا اللاعب ليس من المافيا';
        actions[p.id]='investigate:$target';out={'ok':true,'result':investigations[p.id]};
      } else if(action=='vote' && phase=='day'){
        actions[p.id]='vote:$target';out={'ok':true};
      } else if(action=='investigate' && phase=='night' && p.role=='محقق' && (actions[p.id]??'').startsWith('investigate:')){
        out={'ok':false,'error':'لقد استعملت التحقيق ديالك هاد الليلة. تقدر تحقق مع لاعب واحد فقط.'};
      } else out={'ok':false,'error':'لا يمكنك تنفيذ هذا الإجراء الآن'};
    }
    r.response.write(jsonEncode(out)); await r.response.close();
  }

  P? _player(String? key) {
    if(key==null)return null;
    final id=tokens.entries.where((e)=>e.value==key).map((e)=>e.key).firstOrNull;
    if(id==null)return null;
    return players.where((p)=>p.id==id).firstOrNull;
  }
  void _checkWinner(){
    final alive=players.where((p)=>p.alive).toList();
    final mafia=alive.where((p)=>p.role=='مافيا').length;
    if(mafia==0){winner='المواطنون';phase='ended';message='انتصار المواطنين! تم كشف جميع أفراد المافيا.';}
    else if(mafia>=alive.length-mafia){winner='المافيا';phase='ended';message='انتصار المافيا!';}
  }
  void dispose(){server?.close(force:true);}
}


const String _webPlayerHtml = r'''<!doctype html><html lang="ar" dir="rtl"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>ليلة المافيا</title><style>*{box-sizing:border-box}body{margin:0;background:#090d18;color:#fff;font-family:Arial,sans-serif;padding:20px}.wrap{max-width:560px;margin:auto}.card{background:#151d2d;border:1px solid #ffffff18;border-radius:18px;padding:20px;margin:14px 0}h1,h2{color:#e7b85c;text-align:center}input,button{width:100%;padding:15px;border-radius:12px;border:0;font-size:17px;margin:7px 0}input{background:#202b40;color:white}button{background:#e7b85c;color:#090d18;font-weight:bold}.muted{color:#9aa6ba;text-align:center}.choice{display:flex;align-items:center;gap:10px;padding:10px;border-bottom:1px solid #ffffff18}.choice input{width:auto}.hidden{display:none}.role{font-size:28px;color:#e7b85c;text-align:center;font-weight:bold}</style><div class="wrap"><h1>ليلة المافيا</h1><section id="join" class="card"><h2>الانضمام إلى الغرفة</h2><p class="muted">دخل الاسم ديالك باش تلعب من المتصفح</p><input id="name" maxlength="24" placeholder="اسم اللاعب"><button onclick="join()">دخول الغرفة</button><p id="joinErr" class="muted"></p></section><section id="game" class="hidden"><div class="card"><h2 id="playerName"></h2><div id="role" class="role">في انتظار توزيع الأدوار</div><p id="alive" class="muted"></p></div><div class="card"><h2 id="phase">الردهة</h2><p id="message" class="muted"></p><p id="result" class="muted"></p></div><div id="actions" class="card hidden"><h2 id="actionTitle"></h2><div id="targets"></div><button onclick="act()">تأكيد الاختيار</button></div></section></div><script>let key='',selected='',base=location.origin;async function req(path,body){let r=await fetch(base+path,{method:body?'POST':'GET',headers:{'Content-Type':'application/json'},body:body?JSON.stringify(body):undefined});return r.json()}async function join(){let n=document.getElementById('name').value.trim();try{let r=await req('/web/join',{name:n});if(!r.ok){document.getElementById('joinErr').textContent=r.error;return}key=r.token;document.getElementById('join').classList.add('hidden');document.getElementById('game').classList.remove('hidden');poll()}catch(e){document.getElementById('joinErr').textContent='تعذر الاتصال بالمسير'}}async function poll(){if(!key)return;try{let s=await req('/player/state?key='+encodeURIComponent(key));if(s.ok){let p=s.player;document.getElementById('playerName').textContent=p.name;document.getElementById('role').textContent=p.role||'في انتظار توزيع الأدوار';document.getElementById('alive').textContent=p.alive?'أنت على قيد اللعب':'تم إقصاؤك';document.getElementById('phase').textContent=({lobby:'في انتظار بدء اللعبة',night:'الليل',day:'النهار',ended:'انتهت اللعبة'})[s.phase]||s.phase;document.getElementById('message').textContent=s.message||'';document.getElementById('result').textContent=s.investigation?'نتيجة التحقيق: '+s.investigation:(s.winner?'الفائز: '+s.winner:'');let role=p.role,investigated=!!s.investigationUsed,needed=s.phase==='day'&&p.alive||s.phase==='night'&&p.alive&&['مافيا','طبيب','محقق'].includes(role)&&!(role==='محقق'&&investigated);let box=document.getElementById('actions');box.classList.toggle('hidden',!needed);if(role==='محقق'&&s.phase==='night'&&p.alive&&investigated){document.getElementById('result').textContent='نتيجة التحقيق: '+(s.investigation||'')+' — استعملت التحقيق ديالك هاد الليلة. لاعب واحد فقط.';}if(needed){document.getElementById('actionTitle').textContent=s.phase==='day'?'التصويت لإقصاء لاعب':({مافيا:'اختر هدف المافيا',طبيب:'اختر من تريد حمايته',محقق:'اختر من تريد التحقيق معه'})[role];let arr=s.targets||[];document.getElementById('targets').innerHTML=arr.map(t=>'<label class="choice"><input type="radio" name="target" value="'+t.id+'">'+t.name+'</label>').join('');}}}catch(e){}setTimeout(poll,1800)}async function act(){let t=document.querySelector('input[name=target]:checked');if(!t)return;let p=await req('/player/state?key='+encodeURIComponent(key));let role=p.player.role,action=p.phase==='day'?'vote':({مافيا:'kill',طبيب:'protect',محقق:'investigate'})[role];let r=await req('/player/action',{key,action,target:t.value});document.getElementById('result').textContent=r.result||r.error||'تم تسجيل اختيارك';}</script></html>''';

class HomePage extends StatelessWidget {
  const HomePage({super.key});
  @override Widget build(BuildContext context)=>Scaffold(body: SafeArea(child: Center(child: Padding(
    padding: const EdgeInsets.symmetric(horizontal:24, vertical:18), child: Column(mainAxisAlignment:MainAxisAlignment.center,children:[
      ClipRRect(borderRadius:BorderRadius.circular(22),child:Image.asset('assets/images/mafia_banner.jpg',height:205,width:double.infinity,fit:BoxFit.cover)),
      const SizedBox(height:18),
      const Text('ليلة المافيا',style:TextStyle(fontSize:32,fontWeight:FontWeight.bold,letterSpacing:1,color:gold)),
      const SizedBox(height:7),const Text('الثقة قد تكون أخطر من الخيانة',style:TextStyle(color:muted)),
      const SizedBox(height:32),
      _bigButton(context,'وضع المسير',Icons.admin_panel_settings,()=>Navigator.push(context,MaterialPageRoute(builder:(_)=>const HostPage()))),
      const SizedBox(height:14),
      _bigButton(context,'وضع اللاعب',Icons.person_search,()=>Navigator.push(context,MaterialPageRoute(builder:(_)=>const PlayerJoinPage()))),
      const SizedBox(height:22),const Text('من 3 إلى 20 لاعباً • أدوار سرية • ليل ونهار',style:TextStyle(color:muted,fontSize:12))
    ])))));
}
Widget _bigButton(BuildContext c,String t,IconData i,VoidCallback f)=>SizedBox(width:double.infinity,height:58,child:FilledButton.icon(onPressed:f,icon:Icon(i),label:Text(t,style:const TextStyle(fontSize:17,fontWeight:FontWeight.bold)),style:FilledButton.styleFrom(backgroundColor:panel,foregroundColor:gold,shape:RoundedRectangleBorder(borderRadius:BorderRadius.circular(16),side:const BorderSide(color:gold,width:.6)))));
Widget titleText(String s)=>Text(s,style:const TextStyle(fontSize:21,fontWeight:FontWeight.bold));
Widget card(Widget child)=>Container(width:double.infinity,padding:const EdgeInsets.all(16),decoration:BoxDecoration(color:panel,borderRadius:BorderRadius.circular(18),border:Border.all(color:Colors.white10)),child:child);
Future<Map<String,dynamic>> post(String url,Map<String,dynamic> body) async {
  final r=await http.post(Uri.parse(url),headers:{'Content-Type':'application/json'},body:jsonEncode(body)).timeout(const Duration(seconds:5));
  return jsonDecode(r.body) as Map<String,dynamic>;
}

class HostPage extends StatefulWidget {const HostPage({super.key});@override State<HostPage> createState()=>_HostPageState();}
class _HostPageState extends State<HostPage>{
  final g=GameServer(); String? ip; String error=''; Timer? timer; Map<String,dynamic> state={}; bool starting=false;
  int mafia=1,doctor=1,detective=1,playerLimit=6; bool showWebQr=false;
  @override void initState(){super.initState();_start();}
  Future<void> _start() async {try{final a=await g.start();if(!mounted)return;setState(()=>ip=a);_fetchState();_startPolling();}catch(e){setState(()=>error='تعذر تشغيل الغرفة: $e');}}
  Future<void> _fetchState() async {try{final r=await http.get(Uri.parse('http://$ip:8765/host/state?key=${g.hostToken}')).timeout(const Duration(seconds:4));if(mounted&&r.statusCode==200)setState(()=>state=jsonDecode(r.body));}catch(_){ } }
  void _startPolling(){timer?.cancel();timer=Timer.periodic(const Duration(seconds:2),(_)=>_fetchState());}
  Future<void> _startGame() async {setState(()=>starting=true);try{final r=await post('http://$ip:8765/host/start',{'key':g.hostToken,'mafia':mafia,'doctor':doctor,'detective':detective,'playerLimit':playerLimit});if(!r['ok'])setState(()=>error=r['error']);}catch(e){setState(()=>error='خطأ في بدء اللعبة: $e');}finally{if(mounted)setState(()=>starting=false);}}
  Future<void> _phase(String cmd) async {try{final r=await post('http://$ip:8765/host/phase',{'key':g.hostToken,'command':cmd});if(!r['ok'])setState(()=>error=r['error']);}catch(e){setState(()=>error='تعذر تنفيذ الأمر: $e');}}
  @override void dispose(){timer?.cancel();g.dispose();super.dispose();}
  @override Widget build(BuildContext context){
    final ps=(state['players'] as List? ?? []).cast<Map>();
    final phase=(state['phase']??'lobby').toString();
    return Scaffold(appBar:AppBar(title:const Text('غرفة المسير'),actions:[IconButton(onPressed:()=>setState(()=>error=''),icon:const Icon(Icons.refresh))]),body:SafeArea(child:ListView(padding:const EdgeInsets.all(16),children:[
      card(Column(crossAxisAlignment:CrossAxisAlignment.start,children:[const Text('لوحة التحكم',style:TextStyle(color:gold,fontWeight:FontWeight.bold)),const SizedBox(height:8),Text('الحالة: ${_phaseName(phase)}'),Text('اللاعبون: ${ps.length}/$playerLimit'),if(ip!=null)Text('عنوان الاتصال: $ip:8765',style:const TextStyle(color:muted,fontSize:12))])),
      const SizedBox(height:14),
      if(phase=='lobby') ...[
        titleText('عدد اللاعبين'),
        card(Row(children:[const Expanded(child:Text('عدد المقاعد')),DropdownButton<int>(value:playerLimit,items:List.generate(18,(i)=>i+3).map((n)=>DropdownMenuItem(value:n,child:Text('$n لاعبين'))).toList(),onChanged:ps.isNotEmpty?null:(v){final n=v??6;setState(()=>playerLimit=n);g.playerLimit=n;})])),
        const SizedBox(height:10),
        FilledButton.icon(onPressed:ip==null?null:()=>setState(()=>showWebQr=!showWebQr),icon:const Icon(Icons.language),label:Text(showWebQr?'إخفاء QR صفحة الويب':'تشغيل واجهة اللاعبين على الويب')) ,
        if(showWebQr && ip!=null) card(Column(children:[const Text('امسح هذا الرمز لفتح واجهة اللاعب في المتصفح',textAlign:TextAlign.center,style:TextStyle(color:gold)),const SizedBox(height:10),QrImageView(data:'http://$ip:8765/web',size:190,backgroundColor:Colors.white),SelectableText('http://$ip:8765/web',style:const TextStyle(color:muted))])),
        titleText('رموز انضمام اللاعبين'),const SizedBox(height:10),
        GridView.builder(shrinkWrap:true,physics:const NeverScrollableScrollPhysics(),gridDelegate:const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount:2,childAspectRatio:.82,crossAxisSpacing:10,mainAxisSpacing:10),itemCount:playerLimit,itemBuilder:(c,i){
          final id='slot${i+1}';final p=ps.where((x)=>x['id']==id).firstOrNull;
          return card(Column(mainAxisAlignment:MainAxisAlignment.center,children:[
            Text('المقعد ${i+1}',style:const TextStyle(color:gold,fontWeight:FontWeight.bold)),
            if(p==null && ip!=null)...[QrImageView(data:'http://$ip:8765/join?slot=$id',size:112,backgroundColor:Colors.white),const Text('امسح الرمز',style:TextStyle(color:muted,fontSize:11))]
            else ...[const Icon(Icons.verified_user,color:Colors.green,size:42),Text((p?['name']??'').toString(),maxLines:1,overflow:TextOverflow.ellipsis)]
          ]));
        }),
        const SizedBox(height:14),titleText('توزيع الأدوار'),const SizedBox(height:8),
        _counter('المافيا',mafia,(v)=>setState(()=>mafia=v),min:1,max:playerLimit),
        _counter('الطبيب',doctor,(v)=>setState(()=>doctor=v),min:0,max:playerLimit),
        _counter('المحقق',detective,(v)=>setState(()=>detective=v),min:0,max:playerLimit),
        Text('المواطنون: ${max(0,playerLimit-mafia-doctor-detective)}',style:const TextStyle(color:muted)),
        const SizedBox(height:12),FilledButton.icon(onPressed:ps.length==playerLimit&&!starting? _startGame:null,icon:const Icon(Icons.play_arrow),label:Text(starting?'جارٍ البدء...':'بدء اللعبة'),style:FilledButton.styleFrom(backgroundColor:gold,foregroundColor:bg)),
      ] else ...[
        card(Column(crossAxisAlignment:CrossAxisAlignment.start,children:[titleText(_phaseName(phase)),const SizedBox(height:6),Text((state['message']??'').toString()),if(state['winner']!=null)Text('الفائز: ${state['winner']}',style:const TextStyle(color:gold,fontSize:20,fontWeight:FontWeight.bold)),if(state['lastDead']!=null)Text('المقصى: ${state['lastDead']}'),if(state['lastSaved']!=null)Text('تمت حماية: ${state['lastSaved']}')])),
        const SizedBox(height:12),titleText('اللاعبون'),const SizedBox(height:8),
        ...ps.map((p)=>card(Row(children:[Icon(p['alive']==true?Icons.person:Icons.person_off,color:p['alive']==true?gold:muted),const SizedBox(width:10),Expanded(child:Text('${p['name']}  •  ${p['role']}')),Text(p['alive']==true?'حي':'مقصى',style:TextStyle(color:p['alive']==true?Colors.green:muted))]))),
        const SizedBox(height:14),titleText('سجل النتائج'),const SizedBox(height:8),
        ...((state['history'] as List? ?? []).map((entry)=>card(Text(entry.toString(),style:const TextStyle(color:muted))))),
        const SizedBox(height:12),
        if(phase=='night')FilledButton(onPressed:()=>_phase('endNight'),style:FilledButton.styleFrom(backgroundColor:gold,foregroundColor:bg),child:const Text('إنهاء الليل وإعلان النتيجة')),
        if(phase=='day')FilledButton(onPressed:()=>_phase('endDay'),style:FilledButton.styleFrom(backgroundColor:gold,foregroundColor:bg),child:const Text('إنهاء التصويت وبدء الليل')),
        if(phase=='ended')FilledButton(onPressed:()=>Navigator.pop(context),child:const Text('إنهاء الجلسة')),
      ],
      if(error.isNotEmpty)Padding(padding:const EdgeInsets.only(top:12),child:Text(error,style:const TextStyle(color:Colors.redAccent))),
      const SizedBox(height:20),const Text('ملاحظة: فعّل نقطة الاتصال في هاتف المسير قبل بدء الغرفة، واتصل بها من بقية الهواتف.',style:TextStyle(color:muted,fontSize:12))
    ])));
  }
  Widget _counter(String label,int value,ValueChanged<int> change,{int min=0,int max=6})=>card(Row(children:[Expanded(child:Text(label)),IconButton(onPressed:value>min?()=>change(value-1):null,icon:const Icon(Icons.remove_circle_outline)),Text('$value',style:const TextStyle(fontSize:18)),IconButton(onPressed:value<max&&mafia+doctor+detective<playerLimit?()=>change(value+1):null,icon:const Icon(Icons.add_circle_outline))]));
  String _phaseName(String p)=>{'lobby':'الردهة','night':'الليل','day':'النهار','ended':'انتهت اللعبة'}[p]??p;
}

class PlayerJoinPage extends StatefulWidget {const PlayerJoinPage({super.key});@override State<PlayerJoinPage> createState()=>_PlayerJoinPageState();}
class _PlayerJoinPageState extends State<PlayerJoinPage> {
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('الانضمام إلى اللعبة')),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(22),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.qr_code_scanner, size: 72, color: gold),
              const SizedBox(height: 16),
              titleText('امسح رمز المسير'),
              const SizedBox(height: 8),
              const Text(
                'تأكد أنك متصل بنقطة اتصال هاتف المسير.',
                textAlign: TextAlign.center,
                style: TextStyle(color: muted),
              ),
              const SizedBox(height: 22),
              FilledButton.icon(
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => ScannerPage()),
                ),
                icon: const Icon(Icons.camera_alt),
                label: const Text('فتح الكاميرا ومسح QR'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class ScannerPage extends StatefulWidget {const ScannerPage({super.key});@override State<ScannerPage> createState()=>_ScannerPageState();}
class _ScannerPageState extends State<ScannerPage>{
  bool handled=false;
  @override Widget build(BuildContext context)=>Scaffold(appBar:AppBar(title:const Text('مسح رمز اللاعب')),body:MobileScanner(onDetect:(capture){
    if(handled)return;
    final raw=capture.barcodes.firstOrNull?.rawValue;if(raw==null)return;
    final uri=Uri.tryParse(raw);if(uri==null||uri.queryParameters['slot']==null)return;
    handled=true;Navigator.pushReplacement(context,MaterialPageRoute(builder:(_)=>PlayerNamePage(base:'${uri.scheme}://${uri.host}:${uri.port}',slot:uri.queryParameters['slot']!)));
  }));
}

class PlayerNamePage extends StatefulWidget {final String base,slot;const PlayerNamePage({super.key,required this.base,required this.slot});@override State<PlayerNamePage> createState()=>_PlayerNamePageState();}
class _PlayerNamePageState extends State<PlayerNamePage>{
  final name=TextEditingController();String error='';bool busy=false;
  @override void dispose(){name.dispose();super.dispose();}
  Future<void> join() async {setState(()=>busy=true);try{final r=await post('${widget.base}/join?slot=${widget.slot}',{'name':name.text});if(r['ok']&&mounted)Navigator.pushReplacement(context,MaterialPageRoute(builder:(_)=>PlayerPage(base:widget.base,keyToken:r['token'])));else setState(()=>error=r['error']??'تعذر الانضمام');}catch(e){setState(()=>error='تعذر الاتصال بالمسير. تأكد من الشبكة.');}finally{if(mounted)setState(()=>busy=false);}}
  @override Widget build(BuildContext context)=>Scaffold(appBar:AppBar(title:const Text('تأكيد الانضمام')),body:Padding(padding:const EdgeInsets.all(22),child:Column(mainAxisAlignment:MainAxisAlignment.center,children:[
    titleText('شنو الاسم ديالك؟'),const SizedBox(height:18),TextField(controller:name,onChanged:(_)=>setState((){}),decoration:const InputDecoration(labelText:'اسم اللاعب'),textAlign:TextAlign.center),
    const SizedBox(height:16),SizedBox(width:double.infinity,child:FilledButton(onPressed:busy||name.text.trim().isEmpty?null:join,child:Text(busy?'جارٍ الاتصال...':'دخول الغرفة'))),
    if(error.isNotEmpty)Text(error,style:const TextStyle(color:Colors.redAccent))
  ])));
}

class PlayerPage extends StatefulWidget {final String base,keyToken;const PlayerPage({super.key,required this.base,required this.keyToken});@override State<PlayerPage> createState()=>_PlayerPageState();}
class _PlayerPageState extends State<PlayerPage>{
  Timer? timer;Map<String,dynamic> state={};String error='',selected='';bool busy=false;
  @override void initState(){super.initState();_poll();timer=Timer.periodic(const Duration(seconds:2),(_)=>_poll());}
  Future<void> _poll() async {try{final r=await http.get(Uri.parse('${widget.base}/player/state?key=${widget.keyToken}')).timeout(const Duration(seconds:4));if(mounted&&r.statusCode==200)setState(()=>state=jsonDecode(r.body));}catch(_){if(mounted)setState(()=>error='الاتصال بالمسير منقطع. حاول الرجوع إلى الشبكة.');}}
  Future<void> _act(String action) async {setState(()=>busy=true);try{final r=await post('${widget.base}/player/action',{'key':widget.keyToken,'action':action,'target':selected});if(!r['ok'])setState(()=>error=r['error']??'تعذر تنفيذ الاختيار');else setState(()=>error=r['result']??'تم تسجيل اختيارك بسرية.');}catch(_){setState(()=>error='تعذر إرسال الاختيار');}finally{if(mounted)setState(()=>busy=false);}}
  @override void dispose(){timer?.cancel();super.dispose();}
  @override Widget build(BuildContext context){
    final p=(state['player'] as Map?)?.cast<String,dynamic>()??{};
    final role=(p['role']??'').toString(),phase=(state['phase']??'lobby').toString();
    final targets=(state['targets'] as List? ?? []).cast<Map>();
    final alive=p['alive']==true;
    return Scaffold(backgroundColor:phase=='day'?const Color(0xFF211D25):bg,appBar:AppBar(title:const Text('مساحة اللاعب'),automaticallyImplyLeading:false,backgroundColor:phase=='day'?const Color(0xFF211D25):bg),body:SafeArea(child:ListView(padding:const EdgeInsets.all(18),children:[
      if(p.isEmpty)card(const Center(child:Padding(padding:EdgeInsets.all(22),child:CircularProgressIndicator(color:gold))))
      else ...[
        card(Column(children:[Text((p['name']??'').toString(),style:const TextStyle(color:muted)),const SizedBox(height:12),
          Icon(_roleIcon(role),size:48,color:gold),const SizedBox(height:8),
          Text(role.isEmpty?'في انتظار توزيع الأدوار':role,style:const TextStyle(fontSize:27,fontWeight:FontWeight.bold,color:gold)),
          const SizedBox(height:6),Text(alive?'أنت على قيد اللعب':'تم إقصاؤك',style:TextStyle(color:alive?Colors.green:muted))
        ])),
        const SizedBox(height:14),card(Column(crossAxisAlignment:CrossAxisAlignment.start,children:[Row(children:[Icon(phase=='day'?Icons.wb_sunny_rounded:Icons.nights_stay_rounded,color:phase=='day'?gold:Colors.indigoAccent),const SizedBox(width:8),Expanded(child:titleText(_phaseName(phase)))]),const SizedBox(height:8),Text((state['message']??'').toString()),if(state['winner']!=null)Text('الفائز: ${state['winner']}',style:const TextStyle(color:gold,fontSize:22))])),
        if(state['investigation']!=null)Padding(padding:const EdgeInsets.only(top:12),child:card(Text('نتيجة التحقيق: ${state['investigation']}',style:const TextStyle(color:gold,fontSize:17)))),
        if(alive && phase=='night' && role=='محقق' && state['investigationUsed']==true)
          card(const Text('استعملت التحقيق ديالك هاد الليلة. تقدر تحقق مع لاعب واحد فقط، وانتظر حتى الليلة القادمة.',style:TextStyle(color:gold))),
        if(alive && phase=='night' && ['مافيا','طبيب','محقق'].contains(role) && !(role=='محقق' && state['investigationUsed']==true)) ...[
          const SizedBox(height:18),titleText(_actionTitle(role)),const SizedBox(height:10),
          ...targets.map((t)=>RadioListTile<String>(value:t['id'],groupValue:selected,activeColor:gold,title:Text(t['name']),onChanged:(v)=>setState(()=>selected=v??''))),
          FilledButton(onPressed:selected.isEmpty||busy?null:()=>_act({'مافيا':'kill','طبيب':'protect','محقق':'investigate'}[role]!),style:FilledButton.styleFrom(backgroundColor:gold,foregroundColor:bg),child:Text(busy?'جارٍ الإرسال...':'تأكيد الاختيار'))
        ],
        if(alive && phase=='day') ...[
          const SizedBox(height:18),titleText('التصويت لإقصاء لاعب'),const SizedBox(height:8),
          ...targets.map((t)=>RadioListTile<String>(value:t['id'],groupValue:selected,activeColor:gold,title:Text(t['name']),onChanged:(v)=>setState(()=>selected=v??''))),
          FilledButton(onPressed:selected.isEmpty||busy?null:()=>_act('vote'),style:FilledButton.styleFrom(backgroundColor:gold,foregroundColor:bg),child:const Text('تأكيد التصويت'))
        ],
        if(!alive)const Padding(padding:EdgeInsets.all(18),child:Text('أنت متفرج الآن. يمكنك متابعة مجريات اللعبة دون التصويت أو تنفيذ المهام.',textAlign:TextAlign.center,style:TextStyle(color:muted))),
      ],
      if(error.isNotEmpty)Padding(padding:const EdgeInsets.only(top:12),child:Text(error,style:const TextStyle(color:gold))),
    ])));
  }
  String _phaseName(String p)=>{'lobby':'في انتظار بدء اللعبة','night':'الليل • وقت تنفيذ المهمة','day':'النهار • وقت التصويت','ended':'انتهت اللعبة'}[p]??p;
  String _actionTitle(String r)=>{'مافيا':'اختر هدف المافيا','طبيب':'اختر من تريد حمايته','محقق':'اختر من تريد التحقيق معه'}[r]??'اختيار';
  IconData _roleIcon(String r)=>{'مافيا':Icons.masks,'طبيب':Icons.medical_services,'محقق':Icons.search,'مواطن':Icons.person}[r]??Icons.hourglass_empty;
}
