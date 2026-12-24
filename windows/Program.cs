using System.IO;
using System.Windows;
using NAudio.Wave;

namespace LightMusic;
static class Program
{
    [STAThread]
    static int Main(string[] args)
    {
        if(!args.Contains("--self-test")) return new Application().Run(new MainWindow());
        try
        {
            static void Check(bool success){if(!success)throw new InvalidOperationException("Check failed");}
            var app=new Application();
            var view=new MainWindow();
            view.Measure(new Size(700,610));view.Arrange(new Rect(0,0,700,610));
            Device[] demo=[new("lamp.local",new string('a',32),true)];
            Check(Store.Restore(Store.Protect(demo)).SequenceEqual(demo));
            using var lamp=new Lamp(new byte[16]);
            byte[] data="test"u8.ToArray();
            Check(lamp.Unpack(lamp.Pack(data)).SequenceEqual(data));
            foreach(int n in new[]{1,2,3,8,24})
                for(int beat=0;beat<n*2;beat++)
                    Check(Enumerable.Range(0,n).Single(i=>Rhythm.Level(i,n,beat,true,true,94)==94)==beat%n);
            var rhythm=new Rhythm();
            var format=WaveFormat.CreateIeeeFloatWaveFormat(48000,2);
            var samples=new float[1920];
            var bytes=new byte[samples.Length*4];
            int hits=0;
            for(int t=0;t<5000;t+=20)
            {
                for(int i=0;i<samples.Length;i++) samples[i]=t%500<80?(float)(.45*Math.Sin(2*Math.PI*55*(i/2)/48000)):0;
                Buffer.BlockCopy(samples,0,bytes,0,bytes.Length);
                if(rhythm.Feed(bytes,bytes.Length,format,t,9,1))hits++;
            }
            Check(hits==10 && rhythm.Period==500);
            Check(rhythm.Early(4950,60) && !rhythm.Beat(5000));
            File.WriteAllText("test-result.txt","PASS: WPF, DPAPI, miIO, lamp groups, audio 120 BPM, prediction");
            return 0;
        }
        catch(Exception ex){File.WriteAllText("test-result.txt",ex.ToString());return 1;}
    }
}
