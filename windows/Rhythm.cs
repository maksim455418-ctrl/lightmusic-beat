using NAudio.Wave;

namespace LightMusic;
sealed class Rhythm
{
    double low, baseline, previous;
    long last=-1000, predicted=-1000;
    readonly Queue<long> intervals=new();
    public double Period {get;private set;}
    public double Energy {get;private set;}
    public bool Feed(byte[] buffer,int length,WaveFormat format,long now,double gain,double speed)
    {
        double energy=0;
        int n=length/format.BlockAlign;
        if(n==0) return false;
        int bytes=format.BitsPerSample/8;
        bool floating=format.Encoding==WaveFormatEncoding.IeeeFloat ||
            format is WaveFormatExtensible ex && ex.SubFormat==new Guid("00000003-0000-0010-8000-00aa00389b71");
        double k=1-Math.Exp(-2*Math.PI*145/format.SampleRate);
        for(int i=0;i<n;i++)
        {
            double sample=0;
            int channels=Math.Min(2,(int)format.Channels);
            for(int j=0;j<channels;j++)
            {
                int pos=i*format.BlockAlign+j*bytes;
                sample+=bytes switch{
                    4 when floating=>BitConverter.ToSingle(buffer,pos),
                    4=>BitConverter.ToInt32(buffer,pos)/2147483648d,
                    3=>((buffer[pos]<<8)|(buffer[pos+1]<<16)|(buffer[pos+2]<<24))/2147483648d,
                    2=>BitConverter.ToInt16(buffer,pos)/32768d,
                    _=>0d};
            }
            low+=k*(sample/channels-low);
            energy+=low*low;
        }
        Energy=Math.Sqrt(energy/n);
        var threshold=Math.Max(.004,baseline*.5)*9/gain;
        bool hit=now-last>Math.Max(260,330/speed) && Energy>baseline+threshold && Energy-previous>threshold*.45;
        baseline+=.09*(Energy-baseline);
        previous=Energy;
        return hit && Beat(now);
    }
    public bool Beat(long now)
    {
        long gap=now-last;
        last=now;
        if(gap is <260 or >1200) intervals.Clear();
        else intervals.Enqueue(gap);
        if(intervals.Count>5) intervals.Dequeue();
        Period=intervals.Count>=3 ? intervals.Average():0;
        return now-predicted>155;
    }
    public bool Early(long now,double lead)
    {
        if(Period==0 || predicted>=last || now-last<Period-lead || now-last>=Period ||
            intervals.Any(t=>Math.Abs(t-Period)>Period*.09)) return false;
        predicted=now;
        return true;
    }
    public static int Level(int index,int total,int beat,bool high,bool alternate,int limit) =>
        high && (!alternate || index==beat%total) ? limit : Math.Max(1,limit*8/100);
}
