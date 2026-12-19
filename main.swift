import SwiftUI
import ImageIO

import Accelerate

struct Frame {
 var bars=[Double](repeating:0,count:24), l=0.0,r=0.0
}
import CoreAudio
import ApplicationServices
let musicID="ru.yandex.desktop.music"
func addr(_ s:AudioObjectPropertySelector)->AudioObjectPropertyAddress{
 AudioObjectPropertyAddress(mSelector:s,mScope:kAudioObjectPropertyScopeGlobal,mElement:kAudioObjectPropertyElementMain)
}
func readProp<T>(_ id:AudioObjectID,_ sel:AudioObjectPropertySelector,_ value:inout T)->Bool{
 var a=addr(sel),n=UInt32(MemoryLayout<T>.size)
 return withUnsafeMutablePointer(to:&value){AudioObjectGetPropertyData(id,&a,0,nil,&n,$0)==0}
}
func musicProcesses()->[AudioObjectID]{
 var a=addr(kAudioHardwarePropertyProcessObjectList),n:UInt32=0
 let hw=AudioObjectID(kAudioObjectSystemObject)
 guard AudioObjectGetPropertyDataSize(hw,&a,0,nil,&n)==0,n>0 else{return []}
 var ids=[AudioObjectID](repeating:0,count:Int(n)/4)
 guard AudioObjectGetPropertyData(hw,&a,0,nil,&n,&ids)==0 else{return []}
 let base=NSRunningApplication.runningApplications(withBundleIdentifier:musicID).first?.bundleURL?.path
 return ids.filter{id in
  var pid:pid_t=0,ref:Unmanaged<CFString>?
  guard readProp(id,kAudioProcessPropertyPID,&pid) else{return false}
  var path=[CChar](repeating:0,count:4096)
  let hasPath=proc_pidpath(pid,&path,UInt32(path.count))>0
  let exe=hasPath ? String(cString:path):""
  if let base,exe.hasPrefix(base+"/Contents/"){return true}
  if readProp(id,kAudioProcessPropertyBundleID,&ref),let s=ref?.takeRetainedValue() as String?{
   return s==musicID || s.hasPrefix(musicID+".")
  }
  return false
 }
}
struct AudioProblem:LocalizedError{
 let message:String
 var errorDescription:String?{message}
}
final class Meter{
 var tap:AudioObjectID=0,dev:AudioObjectID=0,io:AudioDeviceIOProcID?
 var receive: (Frame)->Void = {_ in}
 var a=[Float](),b=[Float](),rate=48000.0
 let queue=DispatchQueue(label:"beat.yandex.audio",qos:.userInteractive)
 func start() throws{
  let ids=musicProcesses()
  guard !ids.isEmpty else{throw AudioProblem(message:"Включите трек в приложении Яндекс Музыка и повторите запуск.")}
  let desc=CATapDescription(stereoMixdownOfProcesses:ids)
  desc.name="LightMusic • Яндекс Музыка";desc.isPrivate=true;desc.muteBehavior = .unmuted
  func ok(_ r:OSStatus,_ msg:String)throws{if r != 0 {throw AudioProblem(message:msg+" ("+String(r)+")")}}
  try ok(AudioHardwareCreateProcessTap(desc,&tap),"Не удалось подключить звук плеера")
  var format=AudioStreamBasicDescription()
  guard readProp(tap,kAudioTapPropertyFormat,&format),format.mFormatFlags & kAudioFormatFlagIsFloat != 0,format.mBitsPerChannel==32,format.mSampleRate>0 else{throw AudioProblem(message:"Неподдерживаемый формат аудио")}
  rate=format.mSampleRate
  let config:[String:Any]=[kAudioAggregateDeviceNameKey:"LightMusic Beat 3",kAudioAggregateDeviceUIDKey:UUID().uuidString,kAudioAggregateDeviceIsPrivateKey:true,kAudioAggregateDeviceTapAutoStartKey:true,kAudioAggregateDeviceTapListKey:[[kAudioSubTapUIDKey:desc.uuid.uuidString,kAudioSubTapDriftCompensationKey:true]]]
  try ok(AudioHardwareCreateAggregateDevice(config as CFDictionary,&dev),"Ошибка аудиоустройства")
  try ok(AudioDeviceCreateIOProcIDWithBlock(&io,dev,queue){[weak self] _,input,_,_,_ in
   self?.consume(UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating:input)))
  },"Ошибка обработки звука")
  try ok(AudioDeviceStart(dev,io),"Разрешите запись системного звука")
 }
 func consume(_ list:UnsafeMutableAudioBufferListPointer){
  guard let first=list.first,let p=first.mData,first.mNumberChannels>0 else{return}
  let x=p.assumingMemoryBound(to:Float.self), y=list.count>1 ? list[1].mData?.assumingMemoryBound(to:Float.self):nil
  let stride=Int(first.mNumberChannels)
  var n=Int(first.mDataByteSize)/4/stride
  if y != nil{n=min(n,Int(list[1].mDataByteSize)/4)}
  for i in 0..<n{a.append(x[i*stride]);b.append(y?[i] ?? x[i*stride+stride-1])}
  if a.count>=Int(rate*0.036){
   receive(analyze(a,b,rate));a.removeAll(keepingCapacity:true);b.removeAll(keepingCapacity:true)
  }
 }
 func stop(){
  if let io{AudioDeviceStop(dev,io);AudioDeviceDestroyIOProcID(dev,io);self.io=nil}
  if dev != 0{AudioHardwareDestroyAggregateDevice(dev);dev=0}
  if tap != 0{AudioHardwareDestroyProcessTap(tap);tap=0}
 }
 deinit{stop()}
}
let fallback=[0x7d52ff,0x6cff3d,0xffa955,0xccdbff,0xffe0c4]
func paint(_ rgb:Int)->Color{Color(red:Double(rgb>>16)/255,green:Double((rgb>>8)&255)/255,blue:Double(rgb&255)/255)}
func coverPalette(_ img:CGImage)->[Int]{
 var pixels=[UInt8](repeating:0,count:64*64*4)
 pixels.withUnsafeMutableBytes{data in
  if let ctx=CGContext(data:data.baseAddress,width:64,height:64,bitsPerComponent:8,bytesPerRow:256,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue){
   ctx.interpolationQuality = .high
   ctx.draw(img,in:CGRect(x:0,y:0,width:64,height:64))
  }
 }
 var bins=[Int:(Double,Double,Double,Double)]()
 for i in stride(from:0,to:pixels.count,by:4){
  let r=Int(pixels[i]),g=Int(pixels[i+1]),b=Int(pixels[i+2]),v=max(r,g,b)
  if v<18 || pixels[i+3]<120 {continue}
  let idx=(r/32)*64+(g/32)*8+b/32
  let w=0.1+Double(v-min(r,g,b))/80
  let p=bins[idx] ?? (0,0,0,0)
  bins[idx]=(p.0+w,p.1+w*Double(r),p.2+w*Double(g),p.3+w*Double(b))
 }
 var chosen=[Int]()
 for p in bins.values.sorted(by:{$0.0>$1.0}){
  let peak=max(p.1,p.2,p.3)
  let r=Int(255*p.1/peak),g=Int(255*p.2/peak),b=Int(255*p.3/peak)
  if chosen.allSatisfy({c in abs((c>>16)-r)+abs(((c>>8)&255)-g)+abs((c&255)-b)>95}){
   chosen.append((r<<16)+(g<<8)+b)
  }
  if chosen.count==5{break}
 }
 if chosen.isEmpty{chosen=[0xffffff]}
 return (0..<5).map{chosen[$0%chosen.count]}
}
func attribute(_ e:AXUIElement,_ key:String)->CFTypeRef?{
 var val:CFTypeRef?;AXUIElementCopyAttributeValue(e,key as CFString,&val);return val
}
func currentTrack()->String?{
 guard AXIsProcessTrusted(),let app=NSRunningApplication.runningApplications(withBundleIdentifier:musicID).first else{return nil}
 let root=AXUIElementCreateApplication(app.processIdentifier)
 AXUIElementSetMessagingTimeout(root,0.35)
 func children(_ e:AXUIElement)->[AXUIElement]{attribute(e,"AXChildren") as? [AXUIElement] ?? []}
 var remaining=180
 func search(_ e:AXUIElement,_ inPlayer:Bool,_ depth:Int)->String?{
  guard remaining>0,depth<20 else{return nil}
  remaining-=1
  let desc=attribute(e,"AXDescription") as? String ?? ""
  let title=attribute(e,"AXTitle") as? String ?? ""
  let player=inPlayer || [desc,title].contains(where:{["Плеер","Player"].contains($0)})
  if player,attribute(e,"AXRole") as? String=="AXLink"{
   for field in ["AXURL","AXValue"]{
    let raw=attribute(e,field)
    let link=(raw as? URL)?.absoluteString ?? (raw as? String ?? "")
    if let id=URLComponents(string:link)?.queryItems?.first(where:{$0.name=="trackId"})?.value,Int64(id) != nil{return id}
   }
  }
  for child in children(e).reversed(){if let id=search(child,player,depth+1){return id}}
  return nil
 }
 for window in (attribute(root,"AXWindows") as? [AXUIElement]) ?? []{
  if let id=search(window,false,0){return id}
 }
 return nil
}
struct Song{
 var name:String,artist:String,art:Data?,swatches:[Int],genre:String
}
let publicSession:URLSession={
 let c=URLSessionConfiguration.ephemeral
 c.httpShouldSetCookies=false;c.httpCookieStorage=nil;c.urlCredentialStorage=nil;c.timeoutIntervalForRequest=6
 return URLSession(configuration:c)
}()
func loadSong(_ id:String)async throws->Song{
 guard Int64(id) != nil,let url=URL(string:"https://api.music.yandex.net/tracks/"+id) else{throw Failure.invalid}
 let (data,_)=try await publicSession.data(from:url)
 guard let obj=try JSONSerialization.jsonObject(with:data) as? [String:Any],let row=(obj["result"] as? [[String:Any]])?.first,let title=row["title"] as? String else{throw Failure.protocolError}
 let album=(row["albums"] as? [[String:Any]])?.first
 let artists=(row["artists"] as? [[String:Any]])?.compactMap{$0["name"] as? String}.joined(separator:", ") ?? ""
 var song=Song(name:title,artist:artists,art:nil,swatches:fallback,genre:album?["genre"] as? String ?? "")
 let path=(row["coverUri"] as? String ?? album?["coverUri"] as? String ?? "").replacingOccurrences(of:"%%",with:"200x200")
 if let cover=URL(string:"https://"+path),let host=cover.host,["avatars.yandex.net","music-avatars.music.yandex.net"].contains(host),let (bytes,_)=try? await publicSession.data(from:cover),bytes.count<3000000,let src=CGImageSourceCreateWithData(bytes as CFData,nil),let img=CGImageSourceCreateImageAtIndex(src,0,nil){
  song.art=bytes;song.swatches=coverPalette(img)
 }
 return song
}
struct Forecast{
 var intervals=[Double](),last=0.0,due=0.0,anticipated=false
 mutating func record(_ now:Double,_ enabled:Bool)->Bool{
  let gap=last==0 ? 2 : now-last
  let already=anticipated && abs(now-due)<0.14
  anticipated=false;last=now;due=0
  if gap<0.31 || gap>1.2{intervals=[]}else{intervals=Array((intervals+[gap]).suffix(5))}
  if enabled && intervals.count>=3{
   let period=intervals.reduce(0,+)/Double(intervals.count)
   if intervals.allSatisfy({abs($0-period)<0.068}){due=now+period}
  }
  return !already
 }
 mutating func early(_ now:Double,_ lead:Double)->Bool{
  guard !anticipated,due>0,now>=due-lead,now<due else{return false}
  anticipated=true;return true
 }
}
func analyze(_ a:[Float],_ b:[Float],_ rate:Double=48000)->Frame{
 var f=Frame()
 f.l=Double(vDSP.rootMeanSquare(a));f.r=Double(vDSP.rootMeanSquare(b))
 for j in 0..<24 {
  let w=2*Double.pi*55*pow(2,Double(j)/3)/rate
  let k=2*cos(w)
  var x=0.0,y=0.0,u=0.0,v=0.0
  for i in a.indices {
   let h=Double(min(i,a.count-1-i,256))/256
   let z=Double(a[i])*h+k*x-y,t=Double(b[i])*h+k*u-v
   y=x;x=z;v=u;u=t
  }
  f.bars[j]=sqrt(max(0,x*x+y*y-k*x*y+u*u+v*v-k*u*v))/Double(a.count)*5
 }
 return f
}
struct Light:Equatable {var level:Int;var color:Int}
let palette=["#7D52FFFF","#6CFF3DFF","#FFA955FF","#CCDBFFFF","#FFE0C4FF"]
let colors=[Color.indigo,.green,.orange,.cyan,Color(red:1,green:0.83,blue:0.65)]
let sides=["Левая","Правая"]
import CommonCrypto
import CryptoKit
import Darwin
typealias Bytes=[UInt8]
enum Failure:String,Error {case network="Нет ответа miIO",auth="Проверьте токен и адрес",protocolError="Команда не поддерживается",invalid="Нужны два токена по 32 знака",cancelled="Остановлено"}
func token(_ text:String)throws->Bytes{
 let b=Array(text.utf8)
 guard b.count==32 else{throw Failure.invalid}
 return try stride(from:0,to:32,by:2).map{ i in
 guard let n=UInt8(String(decoding:b[i...i+1],as:UTF8.self),radix:16) else{throw Failure.invalid};return n}
}
func md(_ b:Bytes)->Bytes{Array(Insecure.MD5.hash(data:Data(b)))}
func crypt(_ input:Bytes,_ secret:Bytes,_ enc:Bool)throws->Bytes{
 let key=md(secret),iv=md(key+secret),size=input.count+16
 var output=Bytes(repeating:0,count:size),n=0
 let result=CCCrypt(CCOperation(enc ? kCCEncrypt:kCCDecrypt),CCAlgorithm(kCCAlgorithmAES),CCOptions(kCCOptionPKCS7Padding),key,16,iv,input,input.count,&output,size,&n)
 guard result==kCCSuccess else{throw Failure.auth}
 return Array(output.prefix(n))
}
func word(_ n:UInt32)->Bytes{withUnsafeBytes(of:n.bigEndian){Array($0)}}
func seal(_ json:Bytes,_ secret:Bytes,_ did:Bytes,_ stamp:UInt32)throws->Bytes{
 let payload=try crypt(json,secret,true)
 var h:Bytes=[0x21,0x31];h+=word(UInt32(payload.count+32)).suffix(2);h+=word(0);h+=did;h+=word(stamp)
 return h+md(h+secret+payload)+payload
}
func unpack(_ p:Bytes,_ secret:Bytes,_ did:Bytes)throws->[String:Any]{
 guard p.count>32,p.prefix(2)==[33,49],Int(p[2])*256+Int(p[3])==p.count,Array(p[8..<12])==did else{throw Failure.auth}
 let body=Array(p.dropFirst(32))
 guard md(Array(p.prefix(16))+secret+body)==Array(p[16..<32]) else{throw Failure.auth}
 var clear=try crypt(body,secret,false)
 while clear.last==0{clear.removeLast()}
 guard let obj=try JSONSerialization.jsonObject(with:Data(clear)) as? [String:Any] else{throw Failure.protocolError}
 return obj
}
func validHost(_ s:String)->Bool{
 if s.lowercased().hasSuffix(".local") {return s.range(of:"^[a-zA-Z0-9-]{1,63}[.]local$",options:[.regularExpression,.caseInsensitive]) != nil}
 let parts=s.split(separator:".",omittingEmptySubsequences:false)
 let nums=parts.compactMap{UInt8($0)}
 guard parts.count==4,nums.count==4 else{return false}
 return nums[0]==10 || (nums[0]==192 && nums[1]==168) || (nums[0]==172 && (16...31).contains(nums[1]))
}
final class Lamp{
 var fd:Int32 = -1,did=Bytes(),stamp:UInt32=0,time=0.0,seq=Int.random(in:100...5000)
 let secret:Bytes
 var previous:Light?,previousRGB=0,rtt=0.12
 init(_ host:String,_ key:Bytes)throws{
  secret=key
  var hints=addrinfo(),res:UnsafeMutablePointer<addrinfo>?
  hints.ai_family=AF_INET;hints.ai_socktype=SOCK_DGRAM
  guard getaddrinfo(host,"54321",&hints,&res)==0,let a=res else{throw Failure.network}
  defer{freeaddrinfo(a)}
  fd=socket(AF_INET,SOCK_DGRAM,0)
  var tv=timeval(tv_sec:1,tv_usec:0)
  guard fd>=0,setsockopt(fd,SOL_SOCKET,SO_RCVTIMEO,&tv,socklen_t(MemoryLayout<timeval>.size))==0,connect(fd,a.pointee.ai_addr,a.pointee.ai_addrlen)==0 else{throw Failure.network}
  let hello=try exchange([33,49,0,32]+Bytes(repeating:255,count:28))
  guard hello.count==32,hello.prefix(4)==[33,49,0,32] else{throw Failure.network}
  did=Array(hello[8..<12]);stamp=hello[12..<16].reduce(UInt32(0)){$0<<8|UInt32($1)}
  time=ProcessInfo.processInfo.systemUptime
 }
 deinit{if fd>=0{close(fd)}}
 func exchange(_ msg:Bytes)throws->Bytes{
  guard send(fd,msg,msg.count,0)==msg.count else{throw Failure.network}
  var input=Bytes(repeating:0,count:4096)
  let n=recv(fd,&input,4096,0)
  guard n>0 else{throw Failure.network}
  return Array(input.prefix(n))
 }
 func call(_ method:String,_ params:[Any])throws->[Any]{
  seq+=1
  let data=try JSONSerialization.data(withJSONObject:["id":seq,"method":method,"params":params] as [String:Any])
  let packet=try seal(Array(data),secret,did,stamp &+ UInt32(ProcessInfo.processInfo.systemUptime-time))
  var discard=Bytes(repeating:0,count:4096)
  for _ in 0..<4 {if recv(fd,&discard,4096,MSG_DONTWAIT)<=0{break}}
  let start=ProcessInfo.processInfo.systemUptime
  let obj=try unpack(exchange(packet),secret,did)
  rtt=0.75*rtt+0.25*(ProcessInfo.processInfo.systemUptime-start)
  guard obj["id"] as? Int==seq else{throw Failure.network}
  guard obj["id"] as? Int==seq,let result=obj["result"] as? [Any] else{throw Failure.protocolError}
  return result
 }
 func check()throws{
  let props=try call("get_prop",["power","bright"])
  guard props.count==2,let p=props.first as? String,["on","off"].contains(p) else{throw Failure.protocolError}
 }
 func apply(_ l:Light,_ rgb:Int)throws{
  if let last=previous,previousRGB==rgb,last.color==l.color,abs(last.level-l.level)<3 && last.level<=l.level{return}

  let ack=try call("set_scene",["color",rgb,max(1,l.level)])
  guard ack.first as? String=="ok" else{throw Failure.protocolError}
  previous=l;previousRGB=rgb
 }
}
func pair(_ f:@escaping(Int)throws->Void)throws{
 let lock=NSLock()
 var problem:Error?
 DispatchQueue.concurrentPerform(iterations:2){i in
  do{try f(i)}catch{lock.lock();problem=error;lock.unlock()}
 }
 if let problem{throw problem}
}
let modes=["Bass","Disco","Stereo","Ambient","Party"]
func effects(_ f:Frame,_ mode:Int,_ gain:Double,_ limit:Double,_ phase:Int)->[Light]{
 let bass=f.bars.prefix(6).max() ?? 0
 let volume=(f.l+f.r)*0.5
 return (0...1).map{i in
  var x=volume,c=(phase+i)%5
  switch mode{
  case 0:x=bass;c=0
  case 1:x=max(volume,f.bars.max() ?? 0)
  case 2:x=i==0 ? f.l:f.r;c=i==0 ? 0:2
  case 3:x=volume*0.65;c=(phase/4+i)%2+3
  default:x=(phase%2==i ? 1:0.14)*max(volume,bass);c=i==0 ? 1:0
  }
  return Light(level:Int(limit*(0.08+0.92*min(1,x*gain))),color:c)
 }
}
struct Pulse {
 var baseline=0.0,previous=0.0,hit = -2.0
 mutating func update(_ f:Frame,_ t:Double,_ gain:Double,_ speed:Double)->Bool{
  let energy=f.bars.prefix(6).reduce(0.0){$0+$1*$1}.squareRoot()
  defer{baseline += (energy-baseline)*0.085;previous=energy}
  let threshold=max(0.005,baseline*0.52)*9/gain
  if t-hit>max(0.31,0.33/speed),energy>baseline+threshold,energy-previous>threshold*0.45{
   hit=t;return true
  }
  return false
 }
}
import Security

struct Vault {
 let service:String
 var query:[String:Any] {
  [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:service,kSecAttrAccount as String:"7635 + A098",kSecAttrSynchronizable as String:false]
 }
 struct Problem:Error {let code:OSStatus}
 func read()throws->[String]? {
  var q=query
  q[kSecReturnData as String]=true
  q[kSecMatchLimit as String]=kSecMatchLimitOne
  var result:CFTypeRef?
  let rc=SecItemCopyMatching(q as CFDictionary,&result)
  if rc==errSecItemNotFound{return nil}
  guard rc==errSecSuccess,let d=result as? Data,d.count==32 else{throw Problem(code:rc)}
  return [d.prefix(16),d.suffix(16)].map{$0.map{String(format:"%02x",$0)}.joined()}
 }
 func save(_ pair:[String])throws{
  guard pair.count==2 else{throw Failure.invalid}
  let bytes=try pair.flatMap{try token($0)}
  let value=[kSecValueData as String:Data(bytes)]
  var q=query
  q[kSecAttrLabel as String]="LightMusic Beat • Xiaomi 7635 + A098"
  q[kSecValueData as String]=Data(bytes)
  var rc=SecItemAdd(q as CFDictionary,nil)
  if rc==errSecDuplicateItem {rc=SecItemUpdate(query as CFDictionary,value as CFDictionary)}
  guard rc==errSecSuccess else{throw Problem(code:rc)}
  guard try read()==pair.map({$0.lowercased()}) else{throw Problem(code:errSecDecode)}
 }
 func erase()throws{
  let rc=SecItemDelete(query as CFDictionary)
  if rc != errSecSuccess && rc != errSecItemNotFound{throw Problem(code:rc)}
 }
}
let vault=Vault(service:"local.maksim.LightMusicBeat.miio.v1")

struct Tempo {
 var beats=[Double]()
 mutating func add(_ now:Double)->Int{
  if let last=beats.last,now-last>2 {beats=[]}
  beats.append(now)
  beats=Array(beats.suffix(13))
  guard beats.count>=5 else{return 0}
  let gaps=zip(beats.dropFirst(),beats).map{$0.0-$0.1}.filter{$0>=0.30 && $0<=1.5}
  guard gaps.count>=4 else{return 0}
  let mid=gaps.sorted()[gaps.count/2]
  var total=0.0,n=0
  for gap in gaps{
   let units=gap>mid*1.65 ? 2:1
   if abs(gap/Double(units)-mid)<max(0.064,mid*0.14){
    total+=gap;n+=units
   }
  }
  guard n>=4,total>0 else{return 0}
  return Int((60*Double(n)/total).rounded())
 }
}
func flash(_ count:Int,_ high:Bool,_ alternate:Bool,_ cycle:Bool,_ limit:Int)->[Light]{
 (0...1).map{i in
  let lit=high && (!alternate || i==(max(1,count)-1)%2)
  let c=cycle ? (max(1,count)-1)%palette.count:0
  return Light(level:lit ? limit:max(2,Int(Double(limit)*0.08)),color:c)
 }
}

class Model:ObservableObject{
 @Published var song=Song(name:"Яндекс Музыка",artist:"Ожидаю плеер",art:nil,swatches:fallback,genre:"")
 @Published var useArt=true; @Published var anticipate=true
 @Published var lead=0.075
 @Published var energy=0
 @Published var manual=""
 @Published var access=false
 var forecast=Forecast(),flashAt = -2.0
 var metadata:Timer?,searching=false,trackID="",pendingID=""
 var lastSeen=0.0
 func refresh(){
  access=AXIsProcessTrusted()
  guard !searching else{return}
  if !access {if trackID.isEmpty{song.artist="Нужен доступ к плееру или ссылка на трек"};return}
  searching=true
  DispatchQueue.global(qos:.utility).async{
   let id=currentTrack()
   DispatchQueue.main.async{
    self.searching=false
    if let id{self.selectSong(id)}
    else if self.trackID.isEmpty{self.song.artist="Откройте плеер или вставьте ссылку на трек"}
   }
  }
 }
 func selectSong(_ id:String){
  guard id != trackID,id != pendingID else{return}
  pendingID=id
  Task { @MainActor in
   let result=try? await loadSong(id)
   guard self.pendingID==id else{return}
   self.pendingID=""
   if let result{
    self.trackID=id;self.song=result;self.forecast=Forecast();self.tempo=Tempo();self.bpm=0
   }else{self.song=Song(name:"Нет данных трека",artist:"Резервная палитра",art:nil,swatches:fallback,genre:"");self.trackID=""}
  }
 }
 func fromLink(){
  let s=manual.trimmingCharacters(in:.whitespacesAndNewlines)
  let id=URLComponents(string:s)?.queryItems?.first(where:{$0.name=="trackId"})?.value ?? URL(string:s)?.lastPathComponent ?? s
  guard Int64(id) != nil else{status="Вставьте ссылку на трек Яндекс Музыки.";return}
  selectSong(id);manual=""
 }
 var swatches:[Int]{useArt ? song.swatches:fallback}
 func monitor(){
  refresh()
  metadata=Timer.scheduledTimer(withTimeInterval:3,repeats:true){[weak self] _ in self?.refresh()}
 }

 @Published var addresses=UserDefaults.standard.stringArray(forKey:"lampAddresses") ?? ["",""]
 @Published var bpm=0
 @Published var alternate=true
 @Published var cycle=true
 @Published var remember=true
 @Published var saved=false
 @Published var vaultInfo="Ключи пока не сохранены"
 @Published var confirmErase=false
 var tempo=Tempo(),count=0
 init(){
  if addresses.count != 2 {addresses=["",""]}
  do {
   if let pair=try vault.read(){
    if addresses==["",""]{addresses=["MiBedsideLamp2-7635.local","MiBedsideLamp2-A098.local"]}
    keys=pair;saved=true;real=UserDefaults.standard.bool(forKey:"useLamps");vaultInfo="Загружено из Связки ключей"}
  }catch{vaultInfo="Не удалось открыть Связку ключей";remember=false}
 }
 func savePair(_ values:[String]){
  do{
   try vault.save(values);saved=true;vaultInfo="Сохранено в Связке ключей"
  }catch{vaultInfo="Ошибка записи в Связку ключей"}
 }
 func erasePair(){
  do{
   try vault.erase();keys=["",""];saved=false;remember=false;vaultInfo="Ключи удалены"
  }catch{vaultInfo="Связка ключей недоступна"}
 }

 var pulse=Pulse(),misses=0,retryAt=0.0,sentHigh=false,sendTime=0.0

 @Published var mode=0; @Published var gain=9.0; @Published var speed=1.0; @Published var limit=94.0; @Published var real=false; @Published var demo=false; @Published var running=false
 @Published var bars=Frame().bars; @Published var lamps=[Light](repeating:Light(level:0,color:0),count:2)
 @Published var status="Для света включите «Управлять лампами»."
 var meter:Meter?,timer:Timer?,task:DispatchWorkItem?,frame=Frame(),phase=0,side=0
 var t=0.0,last=0.0,beat=0.0,age=0.0
 func stop(_ message:String="Остановлено. Свет остаётся в последнем состоянии."){
  timer?.invalidate();timer=nil;task?.cancel();task=nil
  meter?.stop();energy=0
  devices=[];meter=nil;running=false;status=message;bars=Frame().bars
 }
 @Published var keys=["",""]
 @Published var reverse=false
 var devices=[Lamp]()
 func start(_ probe:Bool=false,verify:Bool=false){
  if !probe && !verify {UserDefaults.standard.set(real,forKey:"useLamps")}
  if !real && !probe && !verify {run();return}
  let hosts=addresses.map{$0.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()}
  guard hosts.allSatisfy(validHost),hosts[0] != hosts[1] else {status="Укажите два разных локальных IP или имени .local";return}
  let secrets=keys.map{$0.trimmingCharacters(in:.whitespacesAndNewlines)},flag=DispatchWorkItem{}
  running=true;task=flag;status="Проверяю обе лампы…"
  DispatchQueue.global().async{
   do{
    let parsed=try probe ? [[],[]]:secrets.map{try token($0)}
    let start=ProcessInfo.processInfo.systemUptime
    let lock=NSLock()
    var lamps=[Lamp?](repeating:nil,count:2)
    try pair{i in
     let lamp=try Lamp(hosts[i],parsed[i])
     if !probe {try lamp.check()}
     lock.lock();lamps[i]=lamp;lock.unlock()
    }
    let ready=lamps.compactMap{$0}
    let ms=Int((ProcessInfo.processInfo.systemUptime-start)*1000)
    DispatchQueue.main.async{
     guard !flag.isCancelled else{return}
     self.task=nil
     if probe{self.stop("Обе лампы ответили за "+String(ms)+" мс • без авторизации");return}
     UserDefaults.standard.set(hosts,forKey:"lampAddresses")
     if self.remember && (try? vault.read()) != secrets.map({$0.lowercased()}) {self.savePair(secrets)}
     if verify{self.stop("Обе лампы подтвердили ключи.");return}
     self.lead=min(0.15,max(0.035,(ready.map{$0.rtt}.max() ?? 0.1)/2+0.025))
     self.devices=self.reverse ? Array(ready.reversed()):ready
     self.run()
    }
   }catch{let msg=(error as? Failure)?.rawValue ?? "Ошибка miIO"
    DispatchQueue.main.async{if !flag.isCancelled{self.stop(msg)}}
   }
  }
 }
 func run(){
  forecast=Forecast();flashAt = -2;tempo=Tempo();count=0;bpm=0;pulse=Pulse();misses=0;retryAt=0;sentHigh=false;sendTime=0;frame=Frame();running=true;t=0;last=0;age=0;side=0;phase=0;beat=0
  if demo {begin();return}
  status="Подключение Яндекс Музыки…"
  let m=Meter();meter=m
  m.receive={ [weak self,weak m] f in DispatchQueue.main.async{if let m,self?.meter === m {self?.frame=f;self?.age=0;self?.ingest(f)}}}
  do{try m.start();begin()}catch{stop(error.localizedDescription)}
 }
 func begin(){
  status=real ? "Обе лампы авторизованы • miIO":"Предпросмотр • лампы не меняются"
  timer=Timer.scheduledTimer(withTimeInterval:0.05,repeats:true){[weak self] _ in self?.tick()}
 }
 func ingest(_ f:Frame){
  let now=ProcessInfo.processInfo.systemUptime
  if f.l+f.r>0.0005 {lastSeen=now}
  energy=Int(min(100,max(0,0.82*Double(energy)+0.18*min(100,400*(f.l+f.r)))))
  if pulse.update(f,now,gain,speed){
   bpm=tempo.add(now)
   if forecast.record(now,anticipate){count+=1;flashAt=now}
   if mode==0{dispatchPulse(now)}
  }
 }
 func dispatchPulse(_ now:Double){
  if anticipate && now-lastSeen<0.16 && forecast.early(now,lead){count+=1;flashAt=now}
  let high=now-flashAt<0.155
  lamps=flash(count,high,alternate,cycle,Int(limit))
  guard real,task==nil,now>=retryAt,(high != sentHigh || (high && now-sendTime>0.3) || misses>0) else{return}
  sentHigh=high;sendTime=now;transmit()
 }
 func tick(){
  t+=0.05;age+=0.05
  if demo{
   frame.l=0.085+0.06*sin(t*4);frame.r=0.085-0.06*sin(t*4)
   for i in bars.indices{frame.bars[i]=0.14*abs(sin(t*5+Double(i)*0.37))*exp(-Double(i)/20)}
   do {for j in 0..<6 {frame.bars[j]=0.005};frame.bars[1]=0.3*exp(-12*(t*2-floor(t*2)))}
  }else if age>0.45{frame=Frame()}
  for i in bars.indices{bars[i]=max(bars[i]*0.83,min(1,frame.bars[i]*gain*2))}
  if demo{ingest(frame)}
  if ProcessInfo.processInfo.systemUptime-pulse.hit>2 && bpm != 0 {bpm=0}
  if mode==0 {dispatchPulse(ProcessInfo.processInfo.systemUptime);return}
  let active=frame.l+frame.r>0.0005
  if active && t-beat>0.55/speed && (mode != 4 || (frame.bars.prefix(6).max() ?? 0)*gain>0.15){phase+=1;beat=t}
  let next=effects(frame,mode,gain,limit,phase)
  for i in 0...1 {
   let a=mode==3 ? 0.06:min(1,0.4*speed)
   lamps[i]=Light(level:min(Int(limit),Int((Double(lamps[i].level)*(1-a)+Double(next[i].level)*a).rounded())),color:next[i].color)
  }
  guard real,task==nil,t-last>0.34/speed else{return}
  guard active else{status="Жду звук • свет без изменений";return}
  if ProcessInfo.processInfo.systemUptime>=retryAt{transmit()}
 }
 func transmit(){
  let rgb=swatches,targets=lamps,clients=devices,flag=DispatchWorkItem{}
  last=t;task=flag
  DispatchQueue.global().async{
   do{
    try pair{i in if !flag.isCancelled{try clients[i].apply(targets[i],rgb[targets[i].color])}}
    DispatchQueue.main.async{if !flag.isCancelled{self.task=nil;self.misses=0;self.lead=min(0.15,max(0.035,(clients.map{$0.rtt}.max() ?? 0.1)/2+0.025));self.status="Локальная связь • miIO • две лампы"}}
   }catch{let msg=(error as? Failure)?.rawValue ?? "Ошибка ответа"
    let transient=(error as? Failure) == .network
    DispatchQueue.main.async{
     guard !flag.isCancelled else{return}
     self.task=nil;self.misses+=1
     if transient && self.misses<6{
      self.retryAt=ProcessInfo.processInfo.systemUptime+0.12*Double(self.misses)
      self.status="Восстанавливаю связь • попытка "+String(self.misses)
     }else{self.stop(msg)}
    }
   }
  }
 }
}
struct TrackPanel:View{
 @ObservedObject var m:Model
 var body:some View{
  VStack(spacing:7){
   HStack(spacing:14){
    if let d=m.song.art,let image=NSImage(data:d){Image(nsImage:image).resizable().frame(width:68,height:68).clipShape(RoundedRectangle(cornerRadius:10))}
    else{Image(systemName:"music.note").font(.title).frame(width:68,height:68).background(.white.opacity(0.08),in:RoundedRectangle(cornerRadius:10))}
    VStack(alignment:.leading,spacing:4){
     Text(m.song.name).font(.headline).lineLimit(1)
     Text(m.song.artist+(m.song.genre.isEmpty ? "":" · "+m.song.genre)).lineLimit(1).foregroundStyle(.secondary)
     HStack(spacing:4){ForEach(0..<5){i in Capsule().fill(paint(m.swatches[i])).frame(width:30,height:7)};Text("Энергия \(m.energy)%").font(.caption).foregroundStyle(.secondary)}
    }
    Spacer()
    VStack(alignment:.trailing){
     Toggle("Обложка",isOn:$m.useArt)
     Toggle("Прогноз",isOn:$m.anticipate)
     Text("Упреждение ≈ \(Int(m.lead*1000)) мс").font(.caption).foregroundStyle(.secondary)
    }.toggleStyle(.switch).controlSize(.small)
   }
   if m.song.art==nil{
    HStack{TextField("Ссылка на трек или ID",text:$m.manual).onSubmit{m.fromLink()};Button("Загрузить"){m.fromLink()}
     if !m.access{Button("Доступ к плееру"){_=AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt":true] as CFDictionary)}}
    }
   }
  }
 }
}

struct Main:View{
 @ObservedObject var m:Model
 let mint=Color(red:0.35,green:0.96,blue:0.8)
 func control(_ title:String,_ value:Binding<Double>,_ range:ClosedRange<Double>,_ display:String)->some View{
  VStack{HStack{Text(title);Spacer();Text(display).foregroundStyle(mint).monospacedDigit()};Slider(value:value,in:range)}.frame(maxWidth:.infinity)
 }
 var body:some View{
  VStack(spacing:10){
   HStack{Image(systemName:"waveform").foregroundStyle(mint);Text("LightMusic Beat 3").bold();Spacer();Text(m.running ? "●  В работе":"○  Пауза").font(.body).foregroundStyle(mint)}.font(.title)
   TrackPanel(m:m)
   HStack(spacing:14){
    ForEach(0..<2){i in
     let l=m.lamps[i]
     HStack{Circle().fill(paint(m.swatches[l.color])).opacity(0.25+0.0075*Double(l.level)).frame(width:26,height:26).shadow(color:paint(m.swatches[l.color]),radius:13);Text(sides[i]);Spacer();Text("\(l.level) %").monospacedDigit()}.padding().background(.white.opacity(0.06),in:RoundedRectangle(cornerRadius:16))
    }
   }
   VStack{
    HStack(alignment:.bottom,spacing:6){ForEach(0..<24){i in
     Capsule().fill(LinearGradient(colors:[mint,.indigo],startPoint:.bottom,endPoint:.top)).frame(height:4+52*m.bars[i])
    }}.frame(height:58,alignment:.bottom)
    HStack{Text("55 Гц");Spacer();Text("440 Гц");Spacer();Text("3,5 кГц");Spacer();Text("11 кГц")}.foregroundStyle(.secondary).font(.caption)
   }.padding().background(.black.opacity(0.23),in:RoundedRectangle(cornerRadius:16))
   Picker("",selection:$m.mode){ForEach(0..<5){i in Text(modes[i]).tag(i)}}.labelsHidden().pickerStyle(.segmented)
   HStack{
    Toggle("Цвет в такт",isOn:$m.cycle)
    Toggle("По очереди",isOn:$m.alternate)
    Spacer()
    Text(m.bpm>0 ? "≈ \(m.bpm) BPM":"— BPM").font(.system(.title3,design:.rounded).bold()).monospacedDigit().foregroundStyle(mint)
   }.toggleStyle(.switch).controlSize(.small)
   HStack(spacing:24){
    control("Чувствительность",$m.gain,1...16,String(format:"%.1f",m.gain))
    control("Скорость",$m.speed,0.4...1.5,String(format:"%.1f×",m.speed))
    control("Предел яркости",$m.limit,15...100,"\(Int(m.limit)) %")
   }
   HStack{Picker("",selection:$m.demo){Text("Яндекс Музыка").tag(false);Text("Демо").tag(true)}.labelsHidden().frame(width:166);Spacer();Toggle("Управлять лампами",isOn:$m.real).toggleStyle(.switch)}.disabled(m.running)
   HStack{
    ForEach(0..<2){i in TextField("IP или .local · "+String(i+1),text:$m.addresses[i]).textFieldStyle(.roundedBorder)}
    Button("Сеть"){m.start(true)}
   }.disabled(m.running)
   HStack{
    ForEach(0..<2){i in SecureField(i==0 ? "Токен · 1":"Токен · 2",text:$m.keys[i]).textFieldStyle(.roundedBorder)}
    Button("Проверить ключи"){m.start(verify:true)}
   }.disabled(m.running)
   HStack{
    Toggle("Запомнить после проверки",isOn:$m.remember).disabled(m.running)
    Spacer()
    Text(m.vaultInfo).font(.caption).foregroundStyle(.secondary)
    if m.saved {Button("Удалить"){m.confirmErase=true}.disabled(m.running)}
   }.alert("Удалить оба токена из Связки ключей?",isPresented:$m.confirmErase){
    Button("Отмена",role:.cancel){}
    Button("Удалить",role:.destructive){m.erasePair()}
   }
   HStack{Toggle("Первая справа",isOn:$m.reverse).disabled(m.running);Spacer();Text("Цвет и чередование действуют в Bass").font(.caption).foregroundStyle(.secondary)}
   HStack{Text(m.status).font(.callout).foregroundStyle(.secondary).lineLimit(3);Spacer();Button(m.running ? "Стоп":(m.real ? "Запустить свет":"Предпросмотр")){if m.running{m.stop()}else{m.start()}}.buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction)}.frame(height:48)
  }.padding(20).frame(width:660).background(Color(red:0.06,green:0.07,blue:0.12)).tint(mint).preferredColorScheme(.dark)
 }
}
class Delegate:NSObject,NSApplicationDelegate{
 let model=Model()
 var window:NSWindow!
 func applicationDidFinishLaunching(_ notification:Notification){
  window=NSWindow(contentViewController:NSHostingController(rootView:Main(m:model)))
  window.title="LightMusic Beat • 3.1";window.styleMask=[.titled,.closable,.miniaturizable];window.isReleasedWhenClosed=false
  model.monitor()
  window.center();window.makeKeyAndOrderFront(nil);NSApp.activate(ignoringOtherApps:true)
 }
 func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication)->Bool{true}
 func applicationWillTerminate(_ notification:Notification){model.stop()}
}
if CommandLine.arguments.contains("--vault-test"){
 let store=Vault(service:"local.maksim.LightMusicBeat.test."+UUID().uuidString)
 do{
  defer{try? store.erase()}
  let sample=[String(repeating:"ab",count:16),String(repeating:"cd",count:16)]
  try store.save(sample)
  try store.save(Array(sample.reversed()))
  let match=try store.read()==Array(sample.reversed())
  guard match else{exit(2)}
  try store.erase()
  let empty=try store.read()==nil
  print(empty ? "Keychain add/update/read/delete PASS":"FAIL");exit(empty ? 0:1)
 }catch{print("Keychain test:",String(describing:error));exit(1)}
}
if CommandLine.arguments.contains("--art-test"){
 Task.detached{
  do{let song=try await loadSong("69045093");print(song.name,song.genre,song.swatches.map{String(format:"%06x",$0)});exit(song.art==nil ? 1:0)}catch{print(error.localizedDescription);exit(1)}
 }
 dispatchMain()
}
if CommandLine.arguments.contains("--test"){
 precondition(validHost("192.168.1.23") && validHost("lamp.local") && !validHost("8.8.8.8") && !validHost(""))

 var fc=Forecast()
 for i in 1...16{
  let now=Double(i)*0.5
  let early=fc.early(now-0.06,0.08)
  let fired=fc.record(now,true)
  precondition(early != fired && early==(i>=5))
 }
 precondition(!fc.early(8.7,0.08))
 print("Forecast PASS")

 for bpm in [60,90,120,128,140,160,175]{
  var tempo=Tempo(),reading=0
  for i in 0..<18 where i != 12{reading=tempo.add((Double(i)*60/Double(bpm)*23).rounded()/23)}
  print("tempo",bpm,reading);precondition(abs(reading-bpm)<=2)
 }
 for i in 1...12 {
  let levels=flash(i,true,true,true,94)
  precondition(levels[(i-1)%2].level==94 && levels[i%2].level==7 && levels[0].color==(i-1)%5)
  precondition(flash(i,false,true,true,94).allSatisfy{$0.level==7})
  precondition(flash(i,true,false,false,94).allSatisfy{$0.level==94 && $0.color==0})
 }

 let a=(0..<4800).map{Float(sin(Double($0)*2*Double.pi*55/48000)*0.2)}
 let f=analyze(a,a.map{_ in 0})
 precondition(f.bars[0]==f.bars.max() && f.r==0)
 precondition(effects(f,2,6,60,1)[0].level>effects(f,2,6,60,1)[1].level)
 for i in 0..<5 {for p in 0..<20{for l in effects(f,i,9,65,p){precondition(l.level<=65 && palette.indices.contains(l.color))}}}
 let key=try! token("00112233445566778899aabbccddeeff"),did=word(1234)
 let pkt=try! seal(Array(#"{"id":42,"result":["ok"]}"#.utf8),key,did,123)
 let result=try! unpack(pkt,key,did)
 precondition(result["id"] as? Int==42)
 var damaged=pkt;damaged[32]^=1
 precondition((try? unpack(damaged,key,did))==nil)
 for bpm in [90,120,140,160]{
  var pulse=Pulse(),hits=0
  for i in 0..<500{
   let now=Double(i)*0.02
   var sample=Frame()
   let phase=now*Double(bpm)/60
   sample.bars[1]=0.05+0.3*exp(-12*(phase-floor(phase)))
   if pulse.update(sample,now,9,1){hits+=1}
  }
  print(bpm,hits);fflush(stdout);precondition(hits==Int(ceil(Double(bpm)/6)))
 }
 var steady=Pulse()
 for i in 0..<100 {let h=steady.update(f,Double(i)*0.04,9,1);precondition(h==(i==0))}
 print("PASS");exit(0)
}
let application=NSApplication.shared,delegate=Delegate()
application.delegate=delegate;application.setActivationPolicy(.regular);application.run()
