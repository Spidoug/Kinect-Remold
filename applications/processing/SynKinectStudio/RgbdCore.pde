
boolean decodeBgra32ToArgb(byte[] data,int w,int h,int[] out){
  if(data==null||out==null||w<=0||h<=0||data.length!=w*h*4||out.length<w*h)return false;
  for(int i=0,j=0;i<w*h;i++,j+=4){
    int b=data[j]&255,g=data[j+1]&255,r=data[j+2]&255,a=data[j+3]&255;
    out[i]=(a<<24)|(r<<16)|(g<<8)|b;
  }
  return true;
}

// Shared RGB-D transport boundary for built-in and external Studio modules.
// A session owns its transport, calibration and registration state independently.

class RgbSnapshot {
  final int[] pixels;final int width,height;final long capturedMs,frameNumber,timestampUs;
  final PImage image;
  final float syncResidualMs,rawSkewMs,syncToleranceMs,frameQuality;
  RgbSnapshot(int[] pixels,int width,int height,PImage image,long frameNumber,long timestampUs,long capturedMs,float syncResidualMs,float rawSkewMs,float syncToleranceMs,
    float frameQuality){
    this.pixels=pixels;this.width=width;this.height=height;this.image=image;this.frameNumber=frameNumber;
    this.timestampUs=timestampUs;this.capturedMs=capturedMs;this.syncResidualMs=syncResidualMs;
    this.rawSkewMs=rawSkewMs;this.syncToleranceMs=syncToleranceMs;this.frameQuality=constrain(frameQuality,0.05f,1.0f);

  }
}

// Per-frame accelerometer/tilt sample. Identical on Linux and Windows: the
// camera service attaches its latest non-stale sample to every frame, so both
// flags are clear while no fresh status exists (for example during motor travel).
class MotionSample {
  final int FLAG_ACCEL_VALID = 1;
  final int FLAG_TILT_VALID = 2;
  final float COUNTS_PER_G = 819.0f;

  int flags = 0;
  int accelX = 0, accelY = 0, accelZ = 0;
  int tiltTenths = 0;
  long timestampMs = 0;

  boolean accelValid(){ return (flags & FLAG_ACCEL_VALID) != 0; }
  PVector gravityUnit(){
    if (!accelValid()) return null;
    PVector g = new PVector(accelX, accelY, accelZ);
    float m = g.mag();
    if (m < 1e-4f) return null;
    g.div(m);
    return g;
  }

  boolean gravityReliable(){
    if (!accelValid()) return false;
    float counts = sqrt((float)accelX * accelX + (float)accelY * accelY + (float)accelZ * accelZ);

    return counts > COUNTS_PER_G * 0.72f && counts < COUNTS_PER_G * 1.28f;
  }
}

class DepthFrame {
  int frameId, width, height, stride, pixelFormat;
  long frameNumber, timestampUs,arrivalMs;
  short[] depth; // unsigned millimetres; 0 means invalid / missing packet data
  int validCount = 0;
  int plausibleCount = 0;
  boolean deviceCalibrated = false;
  boolean transportRecovered = false;
  MotionSample motion = new MotionSample();

}

class InfraredFrame {
  final short[] samples;final int width,height;final long frameNumber,timestampUs;
  final float quality;
  InfraredFrame(short[] samples,int width,int height,long frameNumber,long timestampUs,float quality){this.samples=samples;this.width=width;this.height=height;this.frameNumber=frameNumber;this.timestampUs=timestampUs;this.quality=constrain(quality,0,1);}
}

class RawRgbFrame {
 final byte[] data;final int width,height,pixelFormat;final long frameNumber,timestampUs;
  // Read-only pixels shared by preview, pose and hand inference for this exact frame.
  private int[] trackingPixels;
  synchronized int[] trackingPixels(KinectSource source){
    if(trackingPixels!=null)return trackingPixels;
    if(source==null||data==null||width<=0||height<=0||width>4096||height>4096)return null;
    int[] pixels=new int[width*height];
    if(!source.decodeRgbPayloadToArgb(data,width,height,pixelFormat,pixels))return null;
    trackingPixels=pixels;
    return pixels;
  }
  private volatile float quality;
  float quality(){
    if(Float.isNaN(quality))synchronized(this){
      if(Float.isNaN(quality))quality=RgbFrameQuality.score(data,width,height,pixelFormat);
    }
    return quality;
  }
 volatile byte[] nv12Cache=null;
 RawRgbFrame(byte[] data,int width,int height,int pixelFormat,long frameNumber,long timestampUs,float quality){this.data=data;
    this.width=width;this.height=height;this.pixelFormat=pixelFormat;this.frameNumber=frameNumber;
    this.timestampUs=timestampUs;this.quality=quality;}
 boolean highQuality(){return pixelFormat==studio.services.scannerProtocol.PIXEL_BAYER_GRBG8&&width==studio.services.scannerProtocol.RGB_HQ_WIDTH&&height==studio.services.scannerProtocol.RGB_HQ_HEIGHT;
    }
}

class RgbdFramePair {
  final DepthFrame depth;final RawRgbFrame rgb;final RawRgbFrame hq;final InfraredFrame infrared;final long sequence,rawSkewUs,residualUs;
  final float syncQuality;
  RgbdFramePair(DepthFrame d,RawRgbFrame r,RawRgbFrame h,InfraredFrame ir,long seq,long raw,long residual,float q){depth=d;
    rgb=r;hq=h;infrared=ir;sequence=seq;rawSkewUs=raw;residualUs=residual;syncQuality=q;}
}

class RgbdSession {
  final AppConfig config=new AppConfig();
  final Calibration calibration=new Calibration();
  final DepthCalibrationStore calibrationStore=new DepthCalibrationStore();
  final ModuleI18n i18n;
  final RgbDepthRegistration registration;
  final KinectSource source;

  RgbdSession(ModuleI18n i18n){
    this.i18n=i18n;
    config.load(studio.services.paths.resource("scanner","config.properties"));
    calibration.configure(config);
    registration=new RgbDepthRegistration(config,calibration);
    source=new KinectSource(config,calibration,i18n);
    source.setHqColorRequested(false);
  }
  void selectDevice(KinectDevice device){selectDevice(device,false);}
  void selectDevice(KinectDevice device,boolean forceReload){
    String id=device==null?"":device.id;
    if(!forceReload&&Objects.equals(calibration.deviceId,id))return;
    int dw=device!=null&&device.depthWidth>0?device.depthWidth:studio.services.scannerProtocol.WIDTH,dh=device!=null&&device.depthHeight>0?device.depthHeight:studio.services.scannerProtocol.HEIGHT;
    DepthCorrectionProfile profile=id.length()==0?null:calibrationStore.load(id,dw,dh);
    calibration.selectDevice(id,profile);registration.clearPreparedFrame();
  }
  void setHqColorRequested(boolean enabled){source.setHqColorRequested(enabled);}
  void setDepthOnlyRequested(boolean enabled){source.setDepthOnlyRequested(enabled);}
  void start(){source.start();}
  void requestStop(){source.requestStop();}
  void requestStop(boolean clearPending){source.requestStop(clearPending);}
  void stop(boolean clearPending){source.stop(clearPending);}
  void clearConsumerPairs(){source.clearConsumerPairs();}
  boolean streamsLive(long staleMs){source.updateLiveness();long now=millis64();return source.running&&source.depthConnected&&source.lastDepthArrivalMs>0&&now-source.lastDepthArrivalMs<=staleMs;
    }
  boolean colorStreamLive(long staleMs){source.updateLiveness();long now=millis64();return source.running&&source.colorConnected&&source.lastColorArrivalMs>0&&now-source.lastColorArrivalMs<=staleMs;}
  void updateLiveness(){source.updateLiveness();}
  void requestReconnect(String reason){source.requestReconnect(reason,false);}
  void requestReconnect(String reason,boolean force){source.requestReconnect(reason,force);
    }
  RgbdFramePair latestRgbdPairAfter(long sequence){return source.latestRgbdPairAfter(sequence);
    }
  DepthFrame latestDepthAfter(long frameNumber){return source.latestDepthAfter(frameNumber);
    }
  float syncResidualMs(){return source.latestSyncResidualMs;}
}


// Shared live-processing utilities. Buffers belong to one producer and never
// escape into archived frames or into a second active inference.
class LiveProcessing {
  static int inferenceThreads(){
    return Math.max(1,Math.min(4,Runtime.getRuntime().availableProcessors()/2));
  }
  static int[] imagePixels(BufferedImage image){
    return ((java.awt.image.DataBufferInt)image.getRaster().getDataBuffer()).getData();
  }
  static ByteBuffer direct(ByteBuffer old,int bytes){
    if(old==null||old.capacity()!=bytes)return ByteBuffer.allocateDirect(bytes).order(ByteOrder.nativeOrder());
    return old.clear();
  }
}

// Full-resolution RGB-space index. Cell width affects lookup cost only.
// Source pixel order breaks equal-distance ties, independent of traversal.
class DepthProjectionIndex {
  final int cell=16;
  int cols,rows;
  int[] head=new int[0],next=new int[0],mm=new int[0];
  float[] u=new float[0],v=new float[0];
  void reset(int width,int height,int samples){
    cols=(width+cell-1)/cell;rows=(height+cell-1)/cell;
    if(head.length<cols*rows)head=new int[cols*rows];
    Arrays.fill(head,0,cols*rows,-1);
    if(next.length<samples){
      next=new int[samples];mm=new int[samples];u=new float[samples];v=new float[samples];
    }
  }
  int bin(float value,int size){return Math.max(0,Math.min(size-1,(int)(value/cell)));}
  void insert(int index,float x,float y,int depth){
    if(!Float.isFinite(x)||!Float.isFinite(y))return;
    int b=bin(y,rows)*cols+bin(x,cols);
    next[index]=head[b];head[b]=index;u[index]=x;v[index]=y;mm[index]=depth;
  }
  void build(DepthFrame depth,RawRgbFrame rgb,SkeletonCalibration3D cal){
    reset(rgb.width,rgb.height,depth.width*depth.height);
    RgbProjection uv=new RgbProjection();
    Calibration c=cal.sharedCalibration;
    boolean aligned=c.depthWidth==depth.width&&c.depthHeight==depth.height;
    for(int i=0;i<depth.width*depth.height;i++){
      int z=depth.depth[i]&0xffff;
      if(z<350||z>6000)continue;
      z=c.correctedDepthMm(i,z);
      if(z<350||z>6000)continue;
      int ray=aligned?i:cal.pixelIndex(i%depth.width,i/depth.width);
      cal.sharedRegistration.project(ray,z*c.depthScale,uv,0,0);
      if(uv.valid)insert(i,uv.u,uv.v,z);
    }
  }
  // Sample a small neighbourhood and return an actual observed point near
  // its median depth. An isolated hole or wall pixel must not bend a limb.
  final int[] samples=new int[9];
  int supported(float x,float y,float radius,int refMm,int tolerance){
    int n=0;
    float step=max(1,radius*.28f);
    for(int dy=-1;dy<=1;dy++)for(int dx=-1;dx<=1;dx++){
      int i=nearest(x+dx*step,y+dy*step,step,refMm,tolerance);
      if(i<0)continue;
      int pos=n++;
      while(pos>0&&samples[pos-1]>mm[i]){samples[pos]=samples[pos-1];pos--;}
      samples[pos]=mm[i];
    }
    if(n==0)return nearest(x,y,radius,refMm,tolerance);
    int z=samples[n/2];
    int band=max(18,z/45);
    if(refMm>0)band=min(band,tolerance-abs(z-refMm));
    return nearest(x,y,radius,z,max(0,band));
  }
  int nearest(float x,float y,float radius,int refMm,int tolerance){
    float best=radius*radius;int found=-1;
    int left=bin(x-radius,cols),right=bin(x+radius,cols);
    int top=bin(y-radius,rows),bottom=bin(y+radius,rows);
    for(int by=top;by<=bottom;by++)for(int bx=left;bx<=right;bx++){
      for(int i=head[by*cols+bx];i>=0;i=next[i]){
        if(refMm>0&&Math.abs(mm[i]-refMm)>tolerance)continue;
        float dx=x-u[i],dy=y-v[i],d=dx*dx+dy*dy;
        if(d<best||(d==best&&(found<0||i<found))){found=i;best=d;}
      }
    }
    return found;
  }
}


// Preserve the full unsigned 16-bit input range and original RGB transfer curve.
static class MetricPreviewColors {
  static final int[] rgb=new int[65536];
  static {
    rgb[0]=0xFF080B10;
    for(int mm=1;mm<rgb.length;mm++){
      float t=constrain((mm-500)/4000f,0,1),lum=constrain(1.0f-.78f*t,.18f,1.0f);
      int r=round(0x58*lum),g=round(0xC7*lum),b=round(0xF3*lum);
      rgb[mm]=0xFF000000|(r<<16)|(g<<8)|b;
    }
  }
}

// Render-thread sampling. Sensor time is never subtracted from host time.
class PipelineRates {
  final String role;
  final long periodMs=Math.max(250L,Long.getLong("synkinect.metrics.ms",2000L));
  long start=-1,captured,processed,draws,discarded;
  String state="";
  final int instance=System.identityHashCode(this);
  PipelineRates(String role){this.role=role;}
  void render(long input,long output,long drops,String phase,String detail){
    long now=captureClock();
    if(!phase.equals(state)){
      println("event=pipeline_state instance="+instance+" role="+role+" from="+state+" to="+phase);
      state=phase;
    }
    if(start<0||input<captured||output<processed){
      start=now;captured=input;processed=output;draws=0;discarded=drops;
    }
    draws++;
    if(now-start<periodMs)return;
    double hz=1000.0/(now-start);
    println(String.format(Locale.ROOT,"event=pipeline_rates instance=%d role=%s phase=%s capture_fps=%.2f process_fps=%.2f render_fps=%.2f drops=%d %s",
      instance,role,state,(input-captured)*hz,(output-processed)*hz,draws*hz,Math.max(0L,drops-discarded),detail));
    captured=input;processed=output;draws=0;start=now;discarded=drops;
  }
}
