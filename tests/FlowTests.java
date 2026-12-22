import java.nio.*;
import java.util.*;
import java.io.*;
import java.awt.image.BufferedImage;
import javax.imageio.ImageIO;

// In-memory protocol replay. Sensor time is virtual, processing costs use nanoTime.
public class FlowTests extends SynKinectStudio {
  static void require(boolean ok,String label){if(!ok)throw new AssertionError(label);}
  public static void main(String[] args){
    try{new FlowTests().exercise();}
    catch(Throwable e){e.printStackTrace();System.exit(1);}
  }
  class Wire extends LocalTransport {
    byte[] header,payload;
    boolean first;
    long serial;
    void readFully(byte[] dest){
      byte[] src=first?header:payload;
      first=false;
      require(dest.length==src.length,"wire length");
      System.arraycopy(src,0,dest,0,src.length);
    }
    void send(KinectSource s,int mode,int w,int h,int fmt,byte[] data,long sequence,long ms)throws IOException{
      ScannerProtocol p=studio.services.scannerProtocol;
      header=ByteBuffer.allocate(p.FRAME_HEADER_BYTES).order(ByteOrder.LITTLE_ENDIAN)
        .putInt(p.FRAME_MAGIC).putInt(p.VERSION).putInt(mode).putInt(w).putInt(h)
        .putInt(fmt).putInt(data.length).putInt(0).putLong(sequence).putLong(ms).array();
      payload=data;
      first=true;
      s.readFrame(this,s.activeSessionMask);
    }
  }
  void exercise() throws Exception{
    studio=new StudioController(new StudioServices());
    require(formatCount(999).equals("999")&&formatCount(1000).equals("1.0k")&&
      formatCount(1250).equals("1.3k")&&formatCount(999950).equals("1.0M")&&
      formatCount(1000000000).equals("1.0G"),"count thresholds");
    short[] ramp=unpackIrRaw10(new byte[]{0,0x10,0x28,3,(byte)255},4,1);
    require(Arrays.equals(ramp,new short[]{0,258,512,1023}),"RAW10 bit order");
    System.out.println("model,mode,video_hz_virtual,pairs,pcm_blocks,skipped_by_slow_reader,video_p95_ms,video_max_ms,audio_p95_ms,audio_max_ms,video_over_budget,audio_over_budget");
    for(String id:new String[]{"1414","1473","1517","v2"}){
      replay(id,"RGB-D");
      replay(id,"IR-D");
      replay(id,id.equals("v2")?"RGB-IR-D":"HQ-D");
    }
  }
  String stats(long[] times){
    Arrays.sort(times);
    return String.format(Locale.ROOT,"%.3f,%.3f",times[(int)Math.ceil(.95*times.length)-1]/1e6,times[times.length-1]/1e6);
  }
  void replay(String id,String mode)throws Exception{
    boolean one=id.equals("v2"),hq=mode.equals("HQ-D"),ir=mode.contains("IR"),rgb=!mode.equals("IR-D");
    int w=one?512:640,h=one?424:480,cw=one?1920:hq?1280:640,ch=one?1080:hq?1024:480;
    int ih=one?h:488,hz=hq?15:30;
    var dev=new KinectDevice(id,one?"xbox-one":"xbox-360",id,id,"Ready","","","","","","","infrared",cw,ch,w,h,w,ih,hz,30);
    var registry=studio.services.devices;
    registry.devices.clear();registry.devices.add(dev);registry.selectedKey=dev.registryKey();
    var p=studio.services.scannerProtocol;
    var s=new KinectSource(new AppConfig(),null,new ScannerI18n("en-US"));
    s.negotiatedMaxPayload=p.ABSOLUTE_MAX_PAYLOAD_BYTES;
    s.activeSessionMask=p.STREAM_DEPTH|(ir?p.STREAM_IR:0)|(rgb?p.STREAM_RGB:0)|(hq?p.STREAM_RGB_HQ:0);
    s.sharedFrameSequence=one;
    if(!rgb){
      s.depthOnlyRequested=true;
      require(s.requestedStreams(dev)==p.STREAM_DEPTH,"depth-only default");
      s.config.infraredWithDepth=true;
      require(s.requestedStreams(dev)==s.activeSessionMask,"IR-D subscription");
    }
    Arrays.fill(s.factoryDepthRawToMm,1500);
    byte[] depth=new byte[one?w*h*2:w*h*11/8],infrared=new byte[one?w*ih*2:w*ih*10/8];
    Arrays.fill(depth,(byte)5);Arrays.fill(infrared,(byte)127);
    var wire=new Wire();
    byte[] color=new byte[cw*ch];
    new Random(42).nextBytes(color);
    if(one&&rgb){
      var image=new BufferedImage(cw,ch,BufferedImage.TYPE_BYTE_GRAY);
      image.getRaster().setDataElements(0,0,cw,ch,color);
      var out=new ByteArrayOutputStream();ImageIO.write(image,"jpeg",out);color=out.toByteArray();
    }
    var audio=new SpatialAudioDeviceSession(id,new SpatialAudioConfig());
    var a=studio.services.spatialAudioProtocol;
    byte[] pcm=new byte[a.PAYLOAD_BYTES];new Random(43).nextBytes(pcm);
    int[] received={0,0};
    for(int j=0;j<2;j++){
      final int index=j;
      audio.listeners.add((frame,scan)->{require(frame.frameNumber==scan.frameNumber,"PCM sequence");received[index]++;});
    }
    long[] videoTimes=new long[hz*4],audioTimes=new long[4*a.SAMPLE_RATE/a.SAMPLES];
    int ai=0,lateVideo=0,lateAudio=0;
    for(int i=1;i<=videoTimes.length;i++){
      long ms=1000L+i*1000L/hz,offset=i%7-3;
      long start=System.nanoTime();
      if(ir&&i%2==0)wire.send(s,p.MODE_IR,w,ih,one?p.PIXEL_IR_U16:p.PIXEL_IR_RAW10_PACKED,infrared,one?++wire.serial:i,ms+offset);
      wire.send(s,p.MODE_DEPTH,w,h,one?p.DEPTH_FRAME_MM16:p.PIXEL_DEPTH_RAW11_PACKED,depth,one?++wire.serial:i,ms);
      if(ir&&i%2!=0)wire.send(s,p.MODE_IR,w,ih,one?p.PIXEL_IR_U16:p.PIXEL_IR_RAW10_PACKED,infrared,one?++wire.serial:i,ms+offset);
      if(rgb)wire.send(s,hq?p.MODE_RGB_HQ:p.MODE_RGB,cw,ch,one?p.PIXEL_JPEG:p.PIXEL_BAYER_GRBG8,color,one?++wire.serial:i,ms-offset);
      var pair=s.latestRgbdPairAfter(i-1);
      require(pair!=null&&pair.sequence==i&&pair.depth.timestampUs==ms*1000&&s.depthConnected,"depth "+id+" "+mode);
      if(ir)require(pair.infrared!=null&&pair.infrared.height==h&&pair.infrared.timestampUs==(ms+offset)*1000,"IR sync");
      if(rgb)require((hq?pair.hq:pair.rgb).width==cw,"RGB size");
      if(i<10||i>=20)require(s.takeNewestPair()==pair,"latest reader");
      videoTimes[i-1]=System.nanoTime()-start;
      if(videoTimes[i-1]*hz>1000000000L)lateVideo++;
      while(ai<audioTimes.length&&(ai+1)*a.SAMPLES*hz<=i*a.SAMPLE_RATE){
        start=System.nanoTime();
        audio.validateFrameHeader(a.FRAME_MAGIC,a.VERSION,a.SAMPLE_RATE,a.CHANNELS,a.SAMPLE_FORMAT_S32LE,a.SAMPLES,pcm.length,a.VALID_CHANNEL_MASK,ai+1,ai);
        var frame=audio.decodeFrame(pcm,ai+1,1000L+ai*1000L*a.SAMPLES/a.SAMPLE_RATE,a.VALID_CHANNEL_MASK);
        audio.dispatch(frame,audio.analysis.process(frame));
        audioTimes[ai]=System.nanoTime()-start;
        if(audioTimes[ai]*a.SAMPLE_RATE>1000000000L*a.SAMPLES)lateAudio++;
        ai++;
      }
    }
    require(received[0]==audioTimes.length&&received[1]==received[0],"audio delivery");
    require(s.droppedRgbdPairs==10&&s.pairedFrames==videoTimes.length,"bounded catchup");
    if(rgb)require(Float.isFinite((hq?s.latestRgbdPair.hq:s.latestRgbdPair.rgb).quality()),"quality");
    System.out.printf(Locale.ROOT,"%s,%s,%d,%d,%d,%d,%s,%s,%d,%d%n",id,mode,hz,s.pairedFrames,ai,s.droppedRgbdPairs,stats(videoTimes),stats(audioTimes),lateVideo,lateAudio);
    require(s.sessionSequenceGaps+s.colorSequenceGaps+s.depthSequenceGaps+s.infraredSequenceGaps==0,"false sequence gaps");
    long last=one?wire.serial:videoTimes.length;
    int fmt=one?p.DEPTH_FRAME_MM16:p.PIXEL_DEPTH_RAW11_PACKED;
    wire.send(s,p.MODE_DEPTH,w,h,fmt,depth,last,6000);
    require(s.depthFrames==videoTimes.length,"duplicate accepted");
    wire.send(s,p.MODE_DEPTH,w,h,fmt,depth,last+2,6033);
    require((one?s.sessionSequenceGaps:s.depthSequenceGaps)==1,"missed gap");
    s.resetConnectionState(true);
    require(s.syncIr.isEmpty()&&s.syncDepth.isEmpty()&&s.takeNewestPair()==null,"reconnect");
  }
}
