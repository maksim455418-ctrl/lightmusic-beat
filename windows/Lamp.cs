using System.Buffers.Binary;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace LightMusic;

public record Device(string Host, string Token, bool Enabled);
static class Store
{
    static readonly string Folder = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),"LightMusicBeat");
    static readonly string FileName = Path.Combine(Folder,"devices.bin");
    internal static byte[] Protect(Device[] list) => ProtectedData.Protect(JsonSerializer.SerializeToUtf8Bytes(list),null,DataProtectionScope.CurrentUser);
    internal static Device[] Restore(byte[] bytes) => JsonSerializer.Deserialize<Device[]>(ProtectedData.Unprotect(bytes,null,DataProtectionScope.CurrentUser)) ?? [];
    public static Device[] Read() => File.Exists(FileName) ? Restore(File.ReadAllBytes(FileName)) : [];
    public static void Save(Device[] list)
    {
        Directory.CreateDirectory(Folder);
        File.WriteAllBytes(FileName+".tmp",Protect(list));
        File.Move(FileName+".tmp",FileName,true);
    }
    public static void Clear() { File.Delete(FileName); File.Delete(FileName+".tmp"); }
}

sealed class Lamp(byte[] secret) : IDisposable
{
    readonly UdpClient socket = new(AddressFamily.InterNetwork);
    uint id, stamp;
    int sequence = Random.Shared.Next(100,5000);
    long start;
    public double Delay = 100;
    public void Dispose() => socket.Dispose();
    public static bool Local(IPAddress ip)
    {
        var b=ip.GetAddressBytes();
        return b.Length==4 && (b[0]==10 || b[0]==192 && b[1]==168 || b[0]==172 && b[1] is >=16 and <=31);
    }
    public static async Task<IPAddress> Resolve(string host,CancellationToken ct)
    {
        if(IPAddress.TryParse(host,out var ip) && Local(ip)) return ip;
        if(Regex.IsMatch(host,@"^[A-Za-z0-9-]{1,63}\.local$",RegexOptions.IgnoreCase))
        {
            var ips=await Dns.GetHostAddressesAsync(host,ct);
            if(ips.FirstOrDefault(Local) is {} local) return local;
        }
        throw new InvalidDataException("Укажите локальный IPv4 или имя .local");
    }
    async Task<byte[]> Exchange(byte[] data,CancellationToken ct)
    {
        using var timeout=CancellationTokenSource.CreateLinkedTokenSource(ct);
        timeout.CancelAfter(1400);
        await socket.SendAsync(data.AsMemory(),timeout.Token);
        return (await socket.ReceiveAsync(timeout.Token)).Buffer;
    }
    public async Task Connect(IPAddress ip,CancellationToken ct)
    {
        if(!Local(ip) || secret.Length!=16) throw new InvalidDataException();
        socket.Connect(ip,54321);
        var hello=await Exchange([33,49,0,32,..Enumerable.Repeat((byte)255,28)],ct);
        if(hello.Length!=32 || hello[0]!=33 || hello[1]!=49) throw new InvalidDataException();
        id=BinaryPrimitives.ReadUInt32BigEndian(hello.AsSpan(8));
        stamp=BinaryPrimitives.ReadUInt32BigEndian(hello.AsSpan(12));
        start=Environment.TickCount64;
        var state=await Call("get_prop",["power","bright"],ct);
        if(state.GetArrayLength()!=2 || state[0].GetString() is not ("on" or "off")) throw new InvalidDataException();
    }
    // miIO wire format, matching the macOS client.
    byte[] Crypt(byte[] bytes,bool encrypt)
    {
        using var aes=Aes.Create();
        aes.Key=MD5.HashData(secret);
        byte[] iv=MD5.HashData((byte[])[..aes.Key,..secret]);
        return encrypt ? aes.EncryptCbc(bytes,iv) : aes.DecryptCbc(bytes,iv);
    }
    byte[] Checksum(byte[] packet) => MD5.HashData((byte[])[..packet[..16],..secret,..packet[32..]]);
    internal byte[] Pack(byte[] data)
    {
        byte[] body=Crypt(data,true);
        var packet=new byte[32+body.Length];
        packet[0]=33; packet[1]=49;
        BinaryPrimitives.WriteUInt16BigEndian(packet.AsSpan(2),checked((ushort)packet.Length));
        BinaryPrimitives.WriteUInt32BigEndian(packet.AsSpan(8),id);
        BinaryPrimitives.WriteUInt32BigEndian(packet.AsSpan(12),stamp+(uint)((Environment.TickCount64-start)/1000));
        body.CopyTo(packet,32);
        Checksum(packet).CopyTo(packet,16);
        return packet;
    }
    internal byte[] Unpack(byte[] p)
    {
        if(p.Length<=32 || p[0]!=33 || p[1]!=49 || BinaryPrimitives.ReadUInt16BigEndian(p.AsSpan(2))!=p.Length ||
            BinaryPrimitives.ReadUInt32BigEndian(p.AsSpan(8))!=id ||
            !CryptographicOperations.FixedTimeEquals(Checksum(p),p.AsSpan(16,16))) throw new InvalidDataException();
        return Crypt(p[32..],false);
    }
    async Task<JsonElement> Call(string method,object[] args,CancellationToken ct)
    {
        int request=++sequence;
        var packet=Pack(JsonSerializer.SerializeToUtf8Bytes(new{id=request,method,@params=args}));
        var before=Environment.TickCount64;
        var data=Unpack(await Exchange(packet,ct));
        Delay=Delay*.75+(Environment.TickCount64-before)*.25;
        using var doc=JsonDocument.Parse(data.AsSpan().TrimEnd((byte)0).ToArray());
        var root=doc.RootElement;
        if(root.GetProperty("id").GetInt32()!=request) throw new InvalidDataException();
        return root.GetProperty("result").Clone();
    }
    public async Task Apply(int color,int level,CancellationToken ct)
    {
        var result=await Call("set_scene",["color",color,level],ct);
        if(result[0].GetString()!="ok") throw new InvalidDataException();
    }
}
