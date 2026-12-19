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
func trackNumber(_ link:String)->String?{
 guard let c=URLComponents(string:link) else{return nil}
 if let id=c.queryItems?.first(where:{$0.name=="trackId" || $0.name=="track-id"})?.value,Int64(id) != nil{return id}
 let parts=c.path.split(separator:"/")
 if let i=parts.lastIndex(of:"track"),i+1<parts.count,Int64(parts[i+1]) != nil{return String(parts[i+1])}
 return nil
}
var preparedPlayer:pid_t = -1
func currentTrack()->String?{
 guard AXIsProcessTrusted(),let app=NSRunningApplication.runningApplications(withBundleIdentifier:musicID).first else{return nil}
 let root=AXUIElementCreateApplication(app.processIdentifier)
 AXUIElementSetMessagingTimeout(root,0.35)
 if preparedPlayer != app.processIdentifier{
  preparedPlayer=app.processIdentifier
  AXUIElementSetAttributeValue(root,"AXManualAccessibility" as CFString,kCFBooleanTrue)
 }
 func children(_ e:AXUIElement)->[AXUIElement]{attribute(e,"AXChildren") as? [AXUIElement] ?? []}
 var remaining=1600
 var albumFallback:String?
 func search(_ e:AXUIElement,_ inPlayer:Bool,_ depth:Int)->String?{
  guard remaining>0,depth<28 else{return nil}
  remaining-=1
  let desc=attribute(e,"AXDescription") as? String ?? ""
  let title=attribute(e,"AXTitle") as? String ?? ""
  let player=inPlayer || [desc,title].contains(where:{["плеер","player"].contains($0.trimmingCharacters(in:.whitespacesAndNewlines).lowercased())})
  if player,attribute(e,"AXRole") as? String=="AXLink"{
   for field in ["AXURL","AXValue"]{
    let raw=attribute(e,field)
    let link=(raw as? URL)?.absoluteString ?? (raw as? String ?? "")
    if let id=trackNumber(link){return id}
    if let components=URLComponents(string:link),components.path=="/album",
       let album=components.queryItems?.first(where:{$0.name=="albumId"})?.value,Int64(album) != nil{
     albumFallback="album:"+album
    }
   }
  }
  for child in children(e).reversed(){if let id=search(child,player,depth+1){return id}}
  return nil
 }
 for window in (attribute(root,"AXWindows") as? [AXUIElement]) ?? []{
  if let id=search(window,false,0){return id}
 }
 return albumFallback
}
struct Song{
 var name:String,artist:String,art:Data?,swatches:[Int],genre:String
}
let publicSession:URLSession={
 let c=URLSessionConfiguration.ephemeral;c.requestCachePolicy = .reloadIgnoringLocalCacheData
 c.httpShouldSetCookies=false;c.httpCookieStorage=nil;c.urlCredentialStorage=nil;c.timeoutIntervalForRequest=6
 return URLSession(configuration:c)
}()
func loadSong(_ id:String)async throws->Song{
 if id.hasPrefix("album:"){
  let number=String(id.dropFirst(6))
  guard Int64(number) != nil else{throw Failure.invalid}
  if let result=try? await apiSong(number,isAlbum:true),result.art != nil{return result}
  return try await pageSong(number,isAlbum:true)
 }
 guard Int64(id) != nil else{throw Failure.invalid}
 let primary=try? await apiSong(id)
 if let primary,primary.art != nil{return primary}
 do{
  let page=try await pageSong(id)
  if var song=primary{song.art=page.art;song.swatches=page.swatches;return song}
  return page
 }catch{if let primary{return primary};throw error}
}
func pageSong(_ id:String,isAlbum:Bool=false)async throws->Song{
 guard Int64(id) != nil,let url=URL(string:"https://music.yandex.ru/"+(isAlbum ? "album/":"track/")+id) else{throw Failure.invalid}
 let (data,response)=try await publicSession.data(from:url)
 guard (response as? HTTPURLResponse)?.statusCode==200,let html=String(data:data,encoding:.utf8) else{throw Failure.protocolError}
 func meta(_ key:String)->String?{
  guard let start=html.range(of:"property=\"og:"+key+"\" content=\"")?.upperBound,
        let end=html[start...].firstIndex(of:"\"") else{return nil}
  return String(html[start..<end]).replacingOccurrences(of:"&quot;",with:"\"").replacingOccurrences(of:"&#39;",with:"'").replacingOccurrences(of:"&amp;",with:"&")
 }
 guard let title=meta("title"),let image=meta("image"),let artist=meta("description")?.components(separatedBy:" • ").first else{throw Failure.protocolError}
 return await withCover(Song(name:isAlbum ? "Альбом · "+title : title,artist:artist,art:nil,swatches:fallback,genre:""),image)
}
func apiSong(_ id:String,isAlbum:Bool=false)async throws->Song{
 guard Int64(id) != nil,let url=URL(string:"https://api.music.yandex.net/"+(isAlbum ? "albums/":"tracks/")+id) else{throw Failure.invalid}
 let (data,_)=try await publicSession.data(from:url)
 guard let obj=try JSONSerialization.jsonObject(with:data) as? [String:Any],let row=isAlbum ? obj["result"] as? [String:Any] : (obj["result"] as? [[String:Any]])?.first,let title=row["title"] as? String else{throw Failure.protocolError}
 let album=(row["albums"] as? [[String:Any]])?.first
 let artists=(row["artists"] as? [[String:Any]])?.compactMap{$0["name"] as? String}.joined(separator:", ") ?? ""
 let song=Song(name:isAlbum ? "Альбом · "+title : title,artist:artists,art:nil,swatches:fallback,genre:album?["genre"] as? String ?? "")
 let path=(row["coverUri"] as? String ?? album?["coverUri"] as? String ?? "").replacingOccurrences(of:"%%",with:"200x200")
 return await withCover(song,path.hasPrefix("https://") ? path : "https://"+path)
}
func withCover(_ input:Song,_ link:String)async->Song{
 var song=input
 if let cover=URL(string:link),cover.scheme=="https",let host=cover.host,["avatars.yandex.net","music-avatars.music.yandex.net"].contains(host),let (bytes,_)=try? await publicSession.data(from:cover),bytes.count<3000000,let src=CGImageSourceCreateWithData(bytes as CFData,nil),let img=CGImageSourceCreateImageAtIndex(src,0,nil){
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
struct LampEntry:Identifiable,Codable{
 var id=UUID().uuidString
 var host=""
 var enabled=true
 var secret=""
 enum CodingKeys:String,CodingKey{case id,host,enabled}
 static func initial(_ defaults:UserDefaults)->[LampEntry]{
  if let data=defaults.data(forKey:"lampList"),let list=try? JSONDecoder().decode([LampEntry].self,from:data),!list.isEmpty,Set(list.map{$0.id}).count==list.count{return list}
  let hosts=defaults.stringArray(forKey:"lampAddresses") ?? []
  return ["",""].enumerated().map{i,h in
   LampEntry(id:"original-\(i)",host:hosts.indices.contains(i) && !hosts[i].isEmpty ? hosts[i]:h)
  }
 }
}
import CommonCrypto
import CryptoKit
import Darwin
typealias Bytes=[UInt8]
enum Failure:String,Error {case network="Нет ответа miIO",auth="Проверьте токен и адрес",protocolError="Команда не поддерживается",invalid="Для каждой лампы нужен токен из 32 шестнадцатеричных знаков",cancelled="Остановлено"}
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
func parallelLamps(_ size:Int,_ f:@escaping(Int)throws->Void)throws{
 let lock=NSLock()
 var problem:Error?
 DispatchQueue.concurrentPerform(iterations:size){i in
  do{try f(i)}catch{lock.lock();problem=error;lock.unlock()}
 }
 if let problem{throw problem}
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
  [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:service,kSecAttrSynchronizable as String:false]
 }
 struct Problem:Error {let code:OSStatus}
 func read()throws->[String:String]? {
  var q=query
  q[kSecReturnData as String]=true
  q[kSecMatchLimit as String]=kSecMatchLimitOne
  var result:CFTypeRef?
  let rc=SecItemCopyMatching(q as CFDictionary,&result)
  if rc==errSecItemNotFound{return nil}
  guard rc==errSecSuccess,let d=result as? Data else{throw Problem(code:rc)}
  return try Self.decode(d)
 }
 static func decode(_ d:Data)throws->[String:String]{
  if d.count==32{
   return ["original-0":d.prefix(16).map{String(format:"%02x",$0)}.joined(),"original-1":d.suffix(16).map{String(format:"%02x",$0)}.joined()]
  }
  return try JSONDecoder().decode([String:String].self,from:d)
 }
 func save(_ values:[String:String])throws{
  guard !values.isEmpty else{throw Failure.invalid}
  for value in values.values{_=try token(value)}
  let bytes=try JSONEncoder().encode(values)
  let value=[kSecValueData as String:bytes]
  var q=query
  q[kSecAttrAccount as String]="lamps"
  q[kSecAttrLabel as String]="LightMusic Beat • Xiaomi"
  q[kSecValueData as String]=Data(bytes)
  var rc=SecItemUpdate(query as CFDictionary,value as CFDictionary)
  if rc==errSecItemNotFound {rc=SecItemAdd(q as CFDictionary,nil)}
  guard rc==errSecSuccess else{throw Problem(code:rc)}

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
func flash(_ count:Int,_ high:Bool,_ alternate:Bool,_ cycle:Bool,_ limit:Int,size:Int=2)->[Light]{
 (0..<size).map{i in
  let lit=high && (!alternate || i==(max(1,count)-1)%size)
  let c=cycle ? (max(1,count)-1)%palette.count:0
  return Light(level:lit ? limit:max(2,Int(Double(limit)*0.08)),color:c)
 }
}

class Model:ObservableObject{
 @Published var song=Song(name:"Яндекс Музыка",artist:"Ожидаю плеер",art:nil,swatches:fallback,genre:"")
 @Published var manualRGB=UserDefaults.standard.integer(forKey:"manualRGB")
 @Published var useArt = !UserDefaults.standard.bool(forKey:"fixedColor"){
  didSet{UserDefaults.standard.set(!useArt,forKey:"fixedColor");colorChanged=true}
 }
 var colorChanged=false
 func pick(_ color:Color){
  guard let c=NSColor(color).usingColorSpace(.sRGB) else{return}
  func channel(_ v:CGFloat)->Int{Int((min(1,max(0,v))*255).rounded())}
  manualRGB=max(1,(channel(c.redComponent)<<16) | (channel(c.greenComponent)<<8) | channel(c.blueComponent))
  UserDefaults.standard.set(manualRGB,forKey:"manualRGB")
  useArt=false
 }
  @Published var anticipate=true
 @Published var lead=0.075
 @Published var energy=0
 @Published var access=false
 var forecast=Forecast(),flashAt = -2.0
 var metadata:Timer?,searching=false,trackID="",pendingID=""
 var lastSeen=0.0,missing=0,retryAfter=0.0,generation=0
 func unavailable(){
  missing+=1
  if missing<3 && access{return}
  if !trackID.isEmpty || !pendingID.isEmpty {generation+=1;trackID="";pendingID=""}
  song=Song(name:"Яндекс Музыка",artist:access ? "Не виден текущий трек • вставьте ссылку":"Нужен доступ к плееру или ссылка на трек",art:nil,swatches:fallback,genre:"")
 }
 var previousArtwork:Data?
 var diagnosis=""
 func report(_ value:String){
  if diagnosis != value{diagnosis=value;NSLog("BeatArtwork %@",value)}
 }
 func refresh(){
  access=AXIsProcessTrusted()
  guard !searching else{return}
  if !access {report("access denied");unavailable();return}
  searching=true
  DispatchQueue.global(qos:.utility).async{
   let id=currentTrack()
   DispatchQueue.main.async{
    self.searching=false
    if let id{self.missing=0;self.selectSong(id)}
    else{self.report("no player link");self.unavailable()}
   }
  }
 }
 func selectSong(_ id:String){
  let now=ProcessInfo.processInfo.systemUptime
  if pendingID==id{return}
  if id==trackID && (song.art != nil || now<retryAfter){if !pendingID.isEmpty{generation+=1;pendingID=""};return}
  generation+=1
  let request=generation
  pendingID=id
  report(id.hasPrefix("album:") ? "loading album":"loading track")
  if id != trackID{
   song=Song(name:"Загружаю трек…",artist:"Яндекс Музыка",art:nil,swatches:fallback,genre:"")
   trackID=id;forecast=Forecast();tempo=Tempo();bpm=0
  }
  Task { @MainActor in
   let result=try? await loadSong(id)
   guard self.generation==request else{return}
   self.pendingID="";self.retryAfter=ProcessInfo.processInfo.systemUptime+12
   if let result{
    if let art=result.art{
     if let old=self.previousArtwork{self.report(old==art ? "same artwork":"changed artwork")}
     self.previousArtwork=art
    }
    self.song=result;self.colorChanged=true;self.report(result.art==nil ? "missing art":"art ready")}
   else{self.report("metadata failed");self.song=Song(name:"Нет данных трека",artist:"Повтор через 12 секунд",art:nil,swatches:fallback,genre:"")}
  }
 }
 var chosen:Int{manualRGB==0 ? 0xff8844:manualRGB}
 var swatches:[Int]{useArt ? song.swatches:Array(repeating:chosen,count:5)}
 func monitor(){
  refresh()
  metadata=Timer.scheduledTimer(withTimeInterval:2,repeats:true){[weak self] _ in self?.refresh()}
 }

 @Published var entries=LampEntry.initial(.standard){
  didSet{
   if let data=try? JSONEncoder().encode(entries){UserDefaults.standard.set(data,forKey:"lampList")}
   resetLights()
  }
 }
 var active:[LampEntry]{entries.filter{$0.enabled}}
 func number(_ index:Int)->Int{
  let order=entries.indices.filter{entries[$0].enabled}
  guard order.indices.contains(index) else{return index+1}
  return order[reverse ? order.count-index-1:index]+1
 }
 func resetLights(){lamps=Array(repeating:Light(level:0,color:0),count:active.count)}
 func remove(_ id:String){
  guard !running,entries.count>1 else{return}
  entries.removeAll{$0.id==id}
  if active.isEmpty{entries[0].enabled=true}
 }
 @Published var bpm=0
 @Published var alternate=true
 @Published var cycle=true
 @Published var remember=true
 @Published var saved=false
 @Published var vaultInfo="Ключи загрузятся при подключении"
 @Published var confirmErase=false
 var tempo=Tempo(),count=0
 var savedKeys:[String:String]?
 init(){
  resetLights()
  real=UserDefaults.standard.bool(forKey:"useLamps")
  reverse=UserDefaults.standard.bool(forKey:"reverseLamps")
 }
 func loadKeys()throws{
  if savedKeys==nil{savedKeys=try vault.read() ?? [:]}
  saved = !(savedKeys?.isEmpty ?? true)
  vaultInfo=saved ? "Ключи загружены":"Нет сохранённых ключей"
 }
 func saveKeys(_ changes:[String:String]){
  do{
   try loadKeys()
   let updated=(savedKeys ?? [:]).merging(changes){_,new in new}
   if updated != savedKeys{try vault.save(updated)}
   savedKeys=updated;saved=true;vaultInfo="Сохранено в Связке ключей"
  }catch{vaultInfo="Не удалось сохранить ключи"}
 }
 func eraseKeys(){
  do{
   try vault.erase();savedKeys=[:];for i in entries.indices{entries[i].secret=""};saved=false;remember=false;vaultInfo="Ключи удалены"
  }catch{vaultInfo="Связка ключей недоступна"}
 }

 var pulse=Pulse(),misses=0,retryAt=0.0,sentHigh=false,sendTime=0.0

 @Published var gain=9.0; @Published var speed=1.0; @Published var limit=94.0; @Published var real=false; @Published var demo=false; @Published var running=false
 @Published var bars=Frame().bars; @Published var lamps=[Light]()
 @Published var status="Настройки ламп доступны по кнопке ⚙."
 var meter:Meter?,timer:Timer?,task:DispatchWorkItem?,frame=Frame()
 var t=0.0,age=0.0
 func stop(_ message:String="Остановлено. Свет остаётся в последнем состоянии."){
  timer?.invalidate();timer=nil;task?.cancel();task=nil
  meter?.stop();energy=0
  devices=[];meter=nil;running=false;status=message;bars=Frame().bars
 }
 @Published var reverse=false{didSet{UserDefaults.standard.set(reverse,forKey:"reverseLamps")}}
 var devices=[Lamp]()
 func start(_ probe:Bool=false,verify:Bool=false){
  guard !running else{return}
  let rows=active
  guard !rows.isEmpty else{status="Включите хотя бы одну лампу";return}
  if !probe && !verify {UserDefaults.standard.set(real,forKey:"useLamps")}
  if !real && !probe && !verify {run();return}
  let hosts=rows.map{$0.host.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()}
  guard hosts.allSatisfy(validHost),Set(hosts).count==hosts.count else{status="Укажите разные локальные адреса активных ламп";return}
  if !probe && remember && rows.contains(where:{$0.secret.isEmpty}){
   do{try loadKeys()}catch{status="Нет доступа к Связке ключей";return}
  }
  let secrets=rows.map{row in
   (row.secret.isEmpty && remember ? savedKeys?[row.id] ?? "" : row.secret).trimmingCharacters(in:.whitespacesAndNewlines).lowercased()
  }
  if !probe,let i=secrets.firstIndex(where:{(try? token($0))==nil}){
   status="Проверьте токен лампы №\((entries.firstIndex{$0.id==rows[i].id} ?? i)+1)";return
  }
  let flag=DispatchWorkItem{}
  running=true;task=flag;status="Проверяю лампы…"
  DispatchQueue.global().async{
   do{
    let parsed=try probe ? Array(repeating:Bytes(),count:hosts.count):secrets.map{try token($0)}
    let start=ProcessInfo.processInfo.systemUptime
    let lock=NSLock()
    var lamps=[Lamp?](repeating:nil,count:hosts.count)
    try parallelLamps(hosts.count){i in
     let lamp=try Lamp(hosts[i],parsed[i])
     if !probe {try lamp.check()}
     lock.lock();lamps[i]=lamp;lock.unlock()
    }
    let ready=lamps.compactMap{$0}
    let ms=Int((ProcessInfo.processInfo.systemUptime-start)*1000)
    DispatchQueue.main.async{
     guard !flag.isCancelled else{return}
     self.task=nil
     if probe{self.stop("Ответили лампы (\(hosts.count)) за "+String(ms)+" мс • без авторизации");return}
     if self.remember{self.saveKeys(Dictionary(uniqueKeysWithValues:zip(rows.map{$0.id},secrets)))}
     if verify{self.stop("Проверено ключей: \(ready.count)");return}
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
  forecast=Forecast();flashAt = -2;tempo=Tempo();count=0;bpm=0;pulse=Pulse();misses=0;retryAt=0;sentHigh=false;sendTime=0;frame=Frame();running=true;t=0;age=0
  if demo {begin();return}
  status="Подключение Яндекс Музыки…"
  let m=Meter();meter=m
  m.receive={ [weak self,weak m] f in DispatchQueue.main.async{if let m,self?.meter === m {self?.frame=f;self?.age=0;self?.ingest(f)}}}
  do{try m.start();begin()}catch{stop(error.localizedDescription)}
 }
 func begin(){
  status=real ? "Подключено ламп: \(devices.count)":"Предпросмотр • лампы не меняются"
  timer=Timer.scheduledTimer(withTimeInterval:0.05,repeats:true){[weak self] _ in self?.tick()}
 }
 func ingest(_ f:Frame){
  let now=ProcessInfo.processInfo.systemUptime
  if f.l+f.r>0.0005 {lastSeen=now}
  energy=Int(min(100,max(0,0.82*Double(energy)+0.18*min(100,400*(f.l+f.r)))))
  if pulse.update(f,now,gain,speed){
   bpm=tempo.add(now)
   if forecast.record(now,anticipate){count+=1;flashAt=now}
   dispatchPulse(now)
  }
 }
 func dispatchPulse(_ now:Double){
  if anticipate && now-lastSeen<0.16 && forecast.early(now,lead){count+=1;flashAt=now}
  let high=now-flashAt<0.155
  lamps=flash(count,high,alternate,cycle,Int(limit),size:lamps.count)
  guard real,task==nil,now>=retryAt,(colorChanged || high != sentHigh || (high && now-sendTime>0.3) || misses>0) else{return}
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
  dispatchPulse(ProcessInfo.processInfo.systemUptime)
 }
 func transmit(){
  guard !devices.isEmpty,devices.count==lamps.count else{return}
  let rgb=swatches,targets=lamps,clients=devices,flag=DispatchWorkItem{}
  colorChanged=false;task=flag
  DispatchQueue.global().async{
   do{
    try parallelLamps(clients.count){i in if !flag.isCancelled{try clients[i].apply(targets[i],rgb[targets[i].color])}}
    DispatchQueue.main.async{if !flag.isCancelled{self.task=nil;self.misses=0;self.lead=min(0.15,max(0.035,(clients.map{$0.rtt}.max() ?? 0.1)/2+0.025));self.status="Локальная связь • ламп: \(clients.count)"}}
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
struct ColorSource:View{
 @ObservedObject var m:Model
 var body:some View{
  HStack(spacing:16){
   Group{
    if let data=m.song.art,let image=NSImage(data:data){
     Image(nsImage:image).resizable().scaledToFill().accessibilityLabel("Обложка")
    }else if !m.access{
     Button{_=AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt":true] as CFDictionary)} label:{
      Image(systemName:"lock.open").font(.title2)
     }.buttonStyle(.plain).help("Разрешить доступ к плееру")
    }else{Image(systemName:"music.note").font(.title2).foregroundStyle(.secondary)}
   }.frame(width:58,height:58).background(.white.opacity(0.07)).clipShape(RoundedRectangle(cornerRadius:10))
   Picker("Источник цвета",selection:$m.useArt){
    Text("По обложке").tag(true)
    Text("Вручную").tag(false)
   }.labelsHidden().pickerStyle(.segmented).frame(width:240)
   if !m.useArt{
    ColorPicker("Цвет ламп",selection:Binding(get:{paint(m.chosen)},set:{m.pick($0)}),supportsOpacity:false).labelsHidden().help("Выбрать цвет ламп")
   }
   Spacer()
  }
 }
}

struct LampSettings:View{
 @ObservedObject var m:Model
 @Environment(\.dismiss) var dismiss
 var body:some View{
  VStack(alignment:.leading,spacing:18){
   HStack{
    Label("Настройки ламп",systemImage:"lightbulb.2").font(.title2.bold())
    Spacer()
    Button("Готово"){dismiss()}.buttonStyle(.glassProminent).keyboardShortcut(.defaultAction)
   }
   VStack(spacing:16){
    Toggle("Управлять лампами",isOn:$m.real)
    Divider()
    HStack{
     Text("Активно: \(m.active.count) из \(m.entries.count)").foregroundStyle(.secondary)
     Spacer()
     Button{m.entries.append(LampEntry())}label:{Label("Добавить лампу",systemImage:"plus")}
    }
    ScrollView{
     VStack(spacing:10){
      ForEach($m.entries){$row in
       HStack{
        Toggle("Лампа \((m.entries.firstIndex{$0.id==row.id} ?? 0)+1)",isOn:$row.enabled)
         .disabled(row.enabled && m.active.count==1).frame(width:126,alignment:.leading)
        TextField("IP или .local",text:$row.host).frame(width:194)
        SecureField("Токен",text:$row.secret)
        Button{m.remove(row.id)}label:{Image(systemName:"minus.circle")}.buttonStyle(.plain)
         .disabled(m.entries.count==1).help("Убрать из списка")
       }.textFieldStyle(.roundedBorder)
      }
     }.padding(4)
    }.frame(height:min(210,CGFloat(m.entries.count)*42+10))
    HStack{Button("Проверить сеть"){m.start(true)};Button("Проверить ключи"){m.start(verify:true)};Spacer()}
    Divider()
    Toggle("Обратный порядок",isOn:$m.reverse).disabled(m.active.count<2)
    Toggle("Запомнить после проверки",isOn:$m.remember)
    HStack{
     Text(m.vaultInfo).font(.callout).foregroundStyle(.secondary)
     Spacer()
     if m.saved{Button("Удалить",role:.destructive){m.confirmErase=true}}
    }
   }.toggleStyle(.switch).disabled(m.running)
   .alert("Удалить все токены из Связки ключей?",isPresented:$m.confirmErase){
    Button("Отмена",role:.cancel){}
    Button("Удалить",role:.destructive){m.eraseKeys()}
   }
   Text(m.running && m.timer != nil ? "Остановите светомузыку, чтобы изменить настройки." : m.status).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
  }.padding(26).frame(width:600)
 }
}
struct Main:View{
 @ObservedObject var m:Model
 @State private var settings=false
 @Environment(\.colorScheme) var scheme
 var accent:Color{scheme == .dark ? .mint : .teal}
 var backdrop:some View{
  ZStack{
   Color(nsColor:.windowBackgroundColor)
   RadialGradient(colors:[paint(m.swatches[0]).opacity(0.36),.clear],center:.topLeading,startRadius:0,endRadius:525)
   RadialGradient(colors:[paint(m.swatches[3]).opacity(0.29),.clear],center:.bottomTrailing,startRadius:0,endRadius:480)
  }.ignoresSafeArea()
 }
 func control(_ title:String,_ value:Binding<Double>,_ range:ClosedRange<Double>,_ display:String)->some View{
  VStack(spacing:6){
   HStack{Text(title);Spacer();Text(display).monospacedDigit().foregroundStyle(.secondary)}.font(.callout.weight(.medium))
   Slider(value:value,in:range).accessibilityLabel(title)
  }.frame(maxWidth:.infinity)
 }
 var spectrum:some View{
  VStack(spacing:14){
   HStack{
    ScrollView(.horizontal){
     HStack(spacing:12){
      ForEach(m.lamps.indices,id:\.self){i in
       let l=m.lamps[i]
       let color=paint(m.swatches[l.color])
       let intensity=m.running ? min(1,Double(l.level)/max(1,m.limit)) : 0
       Circle().fill(color).frame(width:14,height:14)
        .shadow(color:color.opacity(0.65),radius:4)
        .opacity(0.22+0.78*intensity)
        .animation(.easeOut(duration:intensity>0.5 ? 0.045 : 0.16),value:intensity)
        .accessibilityLabel("Лампа \(m.number(i))")
        .accessibilityValue("\(l.level)%")
      }
     }.padding(.horizontal,5).padding(.vertical,7)
    }.scrollIndicators(.hidden).frame(height:30)
    Text(m.bpm>0 ? "\(m.bpm) BPM":"— BPM").font(.system(.headline,design:.rounded)).monospacedDigit()
   }
   LinearGradient(colors:[paint(m.swatches[0]),paint(m.swatches[2]),paint(m.swatches[4])],startPoint:.leading,endPoint:.trailing)
    .frame(height:72).mask(alignment:.bottom){
     HStack(alignment:.bottom,spacing:7){
      ForEach(0..<24){i in Capsule().frame(height:4+68*m.bars[i])}
     }
    }
   HStack{Text("55 Гц");Spacer();Text("440 Гц");Spacer();Text("3,5 кГц");Spacer();Text("11 кГц")}.font(.caption).foregroundStyle(.secondary)
  }.padding(20).background(.thinMaterial,in:RoundedRectangle(cornerRadius:24))
 }
 var controls:some View{
  VStack(spacing:18){
   HStack(spacing:24){
    control("Чувствительность",$m.gain,1...16,String(format:"%.1f",m.gain))
    control("Скорость",$m.speed,0.4...1.5,String(format:"%.1f×",m.speed))
    control("Предел яркости",$m.limit,15...100,"\(Int(m.limit)) %")
   }
   Divider()
   HStack{
    Toggle("Динамический цвет",isOn:$m.cycle).disabled(!m.useArt)
    Spacer()
    Toggle("По очереди",isOn:$m.alternate).disabled(m.lamps.count<2)
    Spacer()
    Toggle("Фикс задержки",isOn:$m.anticipate).help("Компенсация задержки ламп ≈ \(Int(m.lead*1000)) мс")
   }.toggleStyle(.switch).controlSize(.small)
  }.padding(20).glassEffect(.regular,in:RoundedRectangle(cornerRadius:26))
 }
 var body:some View{
  VStack(spacing:16){
   HStack{
    Label("LightMusic Beat",systemImage:"waveform").font(.system(.title2,design:.rounded).bold())
    Spacer()
    Picker("Источник звука",selection:$m.demo){Text("Яндекс Музыка").tag(false);Text("Демо").tag(true)}.labelsHidden().pickerStyle(.menu).frame(width:158).disabled(m.running)
    Button{settings=true} label:{Image(systemName:"gearshape").frame(width:24,height:24)}.buttonStyle(.glass).buttonBorderShape(.circle).help("Настройки ламп").accessibilityLabel("Настройки ламп").keyboardShortcut(",",modifiers:.command)
   }
   HStack{
    ColorSource(m:m)
    Text(m.real ? "Активных ламп: \(m.lamps.count)":"Предпросмотр").font(.callout).foregroundStyle(.secondary)
   }
   spectrum
   controls
   HStack(spacing:16){
    Text(m.status).font(.callout).foregroundStyle(.secondary).lineLimit(3)
    Spacer()
    Button{if m.running{m.stop()}else{m.start()}} label:{
     Label(m.running ? "Стоп":(m.real ? "Запустить свет":"Предпросмотр"),systemImage:m.running ? "stop.fill":"play.fill").fontWeight(.semibold).padding(.horizontal,8)
    }.buttonStyle(.glassProminent).controlSize(.large).keyboardShortcut(.defaultAction)
   }.frame(height:48)
  }.padding(24).frame(width:680).background(backdrop).tint(accent)
   .sheet(isPresented:$settings){LampSettings(m:m)}
 }
}
class Delegate:NSObject,NSApplicationDelegate{
 let model=Model()
 var window:NSWindow!
 func applicationDidFinishLaunching(_ notification:Notification){
  window=NSWindow(contentViewController:NSHostingController(rootView:Main(m:model)))
  window.title="LightMusic Beat";window.titleVisibility = .hidden;window.titlebarAppearsTransparent=true;window.styleMask=[.titled,.closable,.miniaturizable];window.isReleasedWhenClosed=false
  if CommandLine.arguments.contains("--request-player"){
   _=AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt":true] as CFDictionary)
  }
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
  for n in [2,1,6]{
   let sample=Dictionary(uniqueKeysWithValues:(0..<n).map{("lamp-\($0)",String(repeating:"ab",count:16))})
   try store.save(sample)
   let match=try store.read()==sample
   guard match else{exit(2)}
  }
  try store.erase()
  let empty=try store.read()==nil
  print(empty ? "Keychain add/update/read/delete PASS":"FAIL");exit(empty ? 0:1)
 }catch{print("Keychain test:",String(describing:error));exit(1)}
}
if CommandLine.arguments.contains("--switch-test"){
 Task { @MainActor in
  let model=Model()
  var old:Data?
  for id in ["112991742","album:11509371","112991742"]{
   model.selectSong(id)
   for _ in 0..<200 where !model.pendingID.isEmpty {try? await Task.sleep(nanoseconds:100_000_000)}
   guard model.trackID==id,let art=model.song.art,NSImage(data:art) != nil,art != old else{exit(1)}
   old=art
  }
  print("Artwork switch PASS");exit(0)
 }
 dispatchMain()
}
if CommandLine.arguments.contains("--art-test"){
 Task.detached{
  do{let id=CommandLine.arguments.last.flatMap{Int64($0)}.map{String($0)} ?? "69045093"
   let song:Song
   if CommandLine.arguments.contains("--page"){song=try await pageSong(id)}
   else if CommandLine.arguments.contains("--api"){song=try await apiSong(id)}
   else{song=try await loadSong(id)}
   print(song.name,song.genre,song.swatches.map{String(format:"%06x",$0)});exit(song.art==nil ? 1:0)}catch{print(error.localizedDescription);exit(1)}
 }
 dispatchMain()
}
if CommandLine.arguments.contains("--test"){
 precondition(trackNumber("music-application://desktop/album/track?albumId=12&trackId=34")=="34")
 precondition(trackNumber("https://music.yandex.ru/album/12/track/34")=="34")
 precondition(trackNumber("https://music.yandex.ru/album/12")==nil)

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
 for n in [1,2,3,8,24]{
  for i in 1...n*2{
   let result=flash(i,true,true,true,94,size:n)
   precondition(result.count==n && result.filter{$0.level==94}.count==1 && result[(i-1)%n].level==94)
   precondition(flash(i,true,false,true,94,size:n).allSatisfy{$0.level==94})
  }
 }
 let legacy=try! Vault.decode(Data(repeating:171,count:32))
 precondition(legacy["original-1"]==String(repeating:"ab",count:16))
 let entry=LampEntry(host:"lamp.local",secret:"private-value")
 let data=try! JSONEncoder().encode(entry)
 precondition(!(String(decoding:data,as:UTF8.self).contains("private-value")))
 print("Lamp counts, legacy keys and preferences PASS")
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
