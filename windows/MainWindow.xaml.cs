using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Shapes;
using System.Windows.Threading;
using NAudio.Wave;
using Windows.Media.Control;
using Windows.Storage.Streams;

namespace LightMusic;
public partial class MainWindow : Window
{
    readonly DispatcherTimer timer=new(){Interval=TimeSpan.FromMilliseconds(20)};
    readonly DispatcherTimer mediaTimer=new(){Interval=TimeSpan.FromSeconds(3)};
    readonly List<(CheckBox active, TextBox address, PasswordBox key)> inputs=[];
    static readonly int[] DefaultColors=[0x72ecdc,0x679dfc,0xad83fc,0xfb7bc2,0xffac79];
    int[] colors=DefaultColors;
    int manual=0x72ecdc,beat,previousColor=-1;
    long flash,begin,lastSample;
    bool running,sending,wasHigh,reading,closing;
    Lamp[] lamps=[];
    WasapiLoopbackCapture? capture;
    Rhythm rhythm=new();
    CancellationTokenSource? run;
    GlobalSystemMediaTransportControlsSessionManager? manager;
    static SolidColorBrush Paint(int rgb)=>new(Color.FromRgb((byte)(rgb>>16),(byte)(rgb>>8),(byte)rgb));
    public MainWindow()
    {
        InitializeComponent();
        timer.Tick+=(_,_)=>Tick();
        mediaTimer.Tick+=async (_,_)=>await UpdateCover();
        Loaded+=async (_,_)=>{
            try {foreach(var d in Store.Read()) AddRow(d);}
            catch {Status.Text="Не удалось прочитать настройки Windows.";}
            if(inputs.Count==0) AddRow(new("","",true));
            ShowPalette();
            mediaTimer.Start();
            await UpdateCover();
        };
        Closing+=(_,_)=>{closing=true;mediaTimer.Stop();Stop();};
        for(int i=0;i<36;i++) Bars.Children.Add(new Rectangle{RadiusX=5,RadiusY=5,Height=4,VerticalAlignment=VerticalAlignment.Bottom,Margin=new Thickness(2),Fill=Paint(colors[i*5/36])});
    }
    void ToggleSettings(object sender,RoutedEventArgs e)=>Panel.Visibility=Panel.IsVisible?Visibility.Collapsed:Visibility.Visible;
    void Add(object sender,RoutedEventArgs e)=>AddRow(new("","",true));
    void AddRow(Device d)
    {
        var row=new DockPanel{Margin=new Thickness(0,3,4,3)};
        var active=new CheckBox{IsChecked=d.Enabled,VerticalAlignment=VerticalAlignment.Center,ToolTip="Использовать эту лампу"};
        var host=new TextBox{Text=d.Host,Width=190,ToolTip="IPv4 или имя .local"};
        var key=new PasswordBox{Password=d.Token,MaxLength=32,Padding=new Thickness(6),Margin=new Thickness(8,0,8,0),ToolTip="Токен Xiaomi (32 знака)"};
        var remove=new Button{Content="−",ToolTip="Убрать из списка"};
        remove.Click+=(_,_)=>{Rows.Children.Remove(row);inputs.RemoveAll(x=>x.address==host);};
        DockPanel.SetDock(remove,Dock.Right);
        row.Children.Add(remove); row.Children.Add(active); row.Children.Add(host);row.Children.Add(key);
        inputs.Add((active,host,key));Rows.Children.Add(row);
    }
    void Forget(object sender,RoutedEventArgs e)
    {
        if(MessageBox.Show("Удалить сохранённые ключи на этом компьютере?","LightMusic",MessageBoxButton.YesNo)!=MessageBoxResult.Yes)return;
        try{Store.Clear();foreach(var r in inputs)r.key.Clear();Remember.IsChecked=false;Status.Text="Ключи удалены";}
        catch{Status.Text="Не удалось удалить настройки";}
    }
    async void Verify(object sender,RoutedEventArgs e)=>await Begin(true);
    async void Toggle(object sender,RoutedEventArgs e){if(running) Stop();else await Begin(false);}
    async Task Begin(bool check)
    {
        if(run!=null)return;
        var source=run=new();
        var ct=source.Token;
        Panel.IsEnabled=Settings.IsEnabled=Real.IsEnabled=Demo.IsEnabled=Start.IsEnabled=false;
        try
        {
            var rows=inputs.Select(i=>new Device(i.address.Text.Trim(),i.key.Password.Trim(),i.active.IsChecked==true)).ToArray();
            var active=rows.Where(d=>d.Enabled).ToArray();
            if(Reverse.IsChecked==true)Array.Reverse(active);
            if(check || Real.IsChecked==true)
            {
                if(active.Length==0 || active.Any(d=>d.Token.Length!=32 || !d.Token.All(Uri.IsHexDigit)))
                    throw new InvalidDataException("Проверьте активные лампы и токены из 32 знаков.");
                Status.Text="Проверяю лампы…";
                var ips=await Task.WhenAll(active.Select(d=>Lamp.Resolve(d.Host,ct)));
                ct.ThrowIfCancellationRequested();
                if(ips.Distinct().Count()!=ips.Length)throw new InvalidDataException("Адреса ламп должны различаться.");
                lamps=active.Select(d=>new Lamp(Convert.FromHexString(d.Token))).ToArray();
                await Task.WhenAll(lamps.Select((l,i)=>l.Connect(ips[i],ct)));
                ct.ThrowIfCancellationRequested();
                if(Remember.IsChecked==true) Store.Save(rows);
                if(check){Stop("Проверено ламп: "+active.Length);return;}
            }
            Dots.Children.Clear();
            int size=lamps.Length>0?lamps.Length:Math.Max(1,active.Length);
            for(int i=0;i<size;i++)Dots.Children.Add(new Ellipse{Width=15,Height=15,Margin=new Thickness(3),Fill=Paint(colors[0]),Opacity=.2});
            rhythm=new();begin=Environment.TickCount64;beat=-1;flash=begin-1000;previousColor=-1;wasHigh=false;
            running=true;
            if(Demo.IsChecked!=true)
            {
                var mic=capture=new WasapiLoopbackCapture();
                mic.DataAvailable+=(_,a)=>{
                    if(ct.IsCancellationRequested || a.BytesRecorded==0)return;
                    var bytes=a.Buffer[..a.BytesRecorded];
                    var now=Environment.TickCount64;
                    Dispatcher.InvokeAsync(()=>{
                        if(ct.IsCancellationRequested)return;
                        lastSample=now;
                        if(rhythm.Feed(bytes,bytes.Length,mic.WaveFormat,now,Gain.Value,Speed.Value))Pulse(now);
                    });
                };
                mic.RecordingStopped+=(_,_)=>Dispatcher.InvokeAsync(()=>{if(!ct.IsCancellationRequested) Stop("Выход звука изменился. Запустите ещё раз.");});
                mic.StartRecording();
            }
            Panel.Visibility=Visibility.Collapsed;
            Start.Content="Стоп";Start.IsEnabled=true;
            Status.Text=lamps.Length==0?"Предпросмотр • лампы не меняются":"Подключено ламп: "+lamps.Length;
            timer.Start();
        }
        catch(InvalidDataException ex) when(ex.Message.StartsWith("Проверьте") || ex.Message.StartsWith("Адреса") || ex.Message.StartsWith("Укажите")){Stop(ex.Message);}
        catch{Stop(running?"Не удалось открыть основной выход звука Windows.":"Ошибка подключения. Проверьте адреса, токены и доступ к сети.");}
    }
    void Stop(string message="Остановлено")
    {
        running=false; timer.Stop();run?.Cancel();run?.Dispose();run=null;
        capture?.Dispose();capture=null;
        foreach(var lamp in lamps)lamp.Dispose();
        lamps=[];sending=false;Start.Content="Запустить";Status.Text=message;
        Start.IsEnabled=Settings.IsEnabled=Panel.IsEnabled=Demo.IsEnabled=Real.IsEnabled=true;
        Tempo.Text="— BPM";
        foreach(Rectangle b in Bars.Children)b.Height=4;
        foreach(Ellipse d in Dots.Children)d.Opacity=.2;
    }
    void Pulse(long now){beat++;flash=now;}
    async void Tick()
    {
        if(!running || run==null)return;
        var ct=run.Token;
        long now=Environment.TickCount64;
        bool demo=Demo.IsChecked==true;
        if(demo && (now-begin)/500>beat){rhythm.Beat(now);Pulse(now);}
        if(!demo && Predict.IsChecked==true && lamps.Length>0 && now-lastSample<160 &&
           rhythm.Early(now,Math.Clamp(lamps.Max(l=>l.Delay)*.5+25,35,145)))Pulse(now);
        bool high=now-flash<155;
        Tempo.Text=demo?"120 BPM":rhythm.Period>0 && now-flash<2000?$"{60_000/rhythm.Period:F0} BPM":"— BPM";
        double power=demo?Math.Exp(-(now-flash)/190d):now-lastSample<180?Math.Min(1,rhythm.Energy*Gain.Value):0;
        for(int i=Bars.Children.Count-1;i>=0;i--)
        {
            var b=(Rectangle)Bars.Children[i];
            b.Height=i==0?4+68*power:((Rectangle)Bars.Children[i-1]).Height;
        }
        int rgb=UseArt.IsChecked==true?colors[Dynamic.IsChecked==true?Math.Max(0,beat)%colors.Length:0]:manual;
        int Level(int i)=>Rhythm.Level(i,Dots.Children.Count,Math.Max(0,beat),high,Alternate.IsChecked==true,(int)Limit.Value);
        for(int i=0;i<Dots.Children.Count;i++)
        {
            var d=(Ellipse)Dots.Children[i];
            if(rgb!=previousColor)d.Fill=Paint(rgb);
            d.Opacity=.18+.82*Level(i)/Limit.Value;
        }
        if(sending || (high==wasHigh && rgb==previousColor))return;
        wasHigh=high;previousColor=rgb;
        if(lamps.Length==0)return;
        sending=true;
        try{await Task.WhenAll(lamps.Select((l,i)=>l.Apply(rgb,Level(i),ct)));}
        catch{if(!ct.IsCancellationRequested)Stop("Потеряна связь с лампой. Проверьте сеть.");}
        finally{if(!ct.IsCancellationRequested)sending=false;}
    }
    void ChangeColor(object sender,RoutedEventArgs e)=>Dynamic.IsEnabled=UseArt.IsChecked==true;
    void Pick(object sender,RoutedEventArgs e)
    {
        var text=Manual.Text.Trim().TrimStart('#');
        if(text.Length!=6 || !int.TryParse(text,System.Globalization.NumberStyles.HexNumber,null,out int rgb) || rgb==0)
        {Status.Text="Введите цвет от #000001 до #FFFFFF";return;}
        manual=rgb;UseArt.IsChecked=false;ChangeColor(sender,e);
    }
    void ShowPalette()
    {
        Palette.Items.Clear();
        foreach(int rgb in colors)
        {
            var b=new Button{Background=Paint(rgb),Width=23,Height=23,Padding=new Thickness(0),Margin=new Thickness(0,3,7,3),ToolTip=$"#{rgb:X6}"};
            b.Click+=(_,e)=>{Manual.Text=$"#{rgb:X6}";Pick(b,e);};
            Palette.Items.Add(b);
        }
        for(int i=0;i<Bars.Children.Count;i++)((Rectangle)Bars.Children[i]).Fill=Paint(colors[i*colors.Length/Bars.Children.Count]);
    }
    string current="";
    async Task UpdateCover()
    {
        if(reading||closing)return;
        reading=true;
        try
        {
            manager??=await GlobalSystemMediaTransportControlsSessionManager.RequestAsync();
            var session=manager.GetSessions().FirstOrDefault(s=>s.SourceAppUserModelId.Contains("yandex",StringComparison.OrdinalIgnoreCase)
                && s.GetPlaybackInfo()?.PlaybackStatus==GlobalSystemMediaTransportControlsSessionPlaybackStatus.Playing) ?? manager.GetCurrentSession();
            if(session==null){ResetArt();return;}
            var meta=await session.TryGetMediaPropertiesAsync();
            string track=session.SourceAppUserModelId+"|"+meta.Artist+"|"+meta.AlbumTitle+"|"+meta.Title;
            if(current==track)return;
            ResetArt();
            if(meta.Thumbnail==null)return;
            using var stream=await meta.Thumbnail.OpenReadAsync();
            if(stream.Size==0 || stream.Size>10_000_000)return;
            using var reader=new DataReader(stream.GetInputStreamAt(0));
            uint count=await reader.LoadAsync((uint)stream.Size);
            var bytes=new byte[count];reader.ReadBytes(bytes);
            using var memory=new MemoryStream(bytes);
            var image=new BitmapImage();
            image.BeginInit();image.CacheOption=BitmapCacheOption.OnLoad;image.DecodePixelWidth=128;image.StreamSource=memory;image.EndInit();image.Freeze();
            var converted=new FormatConvertedBitmap(image,PixelFormats.Bgra32,null,0);
            var pixels=new int[converted.PixelWidth*converted.PixelHeight];
            converted.CopyPixels(pixels,converted.PixelWidth*4,0);
            var chosen=pixels.Select(p=>p&0xFFFFFF).Where(p=>Math.Max(p>>16,Math.Max(p>>8&255,p&255))>70)
                .GroupBy(p=>p&0xE0E0E0).OrderByDescending(g=>g.Count()).Take(5).Select(g=>g.First()).ToArray();
            if(chosen.Length>0)colors=chosen;
            Cover.Source=image;current=track;ShowPalette();
        }
        catch{manager=null;ResetArt();}
        finally{reading=false;}
    }
    void ResetArt(){if(current=="")return;Cover.Source=null;current="";colors=DefaultColors;ShowPalette();}
}
