// ===== SynKinect Studio / Body Tracking block =====
// Reusable backend block: one metric-depth RGB-D session + one SynSkeleton solver
// on a latest-frame worker. Created through StudioProcessingBlocks.openBodyTracking().
//
// Consumers:
//  * frontends poll latest() for an immutable BodyProcessedFrame (pose, body cloud)
//    and consume live images independently of inference exactly like the former Interactivity runtime;
//  * backends subscribe() and receive immutable BodyFrame snapshots through a
//    latest-only mailbox served by their own thread. A slow consumer only drops
//    its own stale frames; it can never block the solver or other consumers.
//
// Ownership: the module that owns a BodyTrackingSession starts it when its tab
// becomes active and stops it on deactivation (see docs/ARCHITECTURE.md, only the
// active single-camera module owns a live transport).

// Kinect v1 20-joint naming (+ optional Kinect v2 hand tip / thumb). Index order
// is part of the BodyFrame contract.
final String[] BODY_FRAME_JOINTS={"HipCenter","Spine","ShoulderCenter","Head","ShoulderLeft","ElbowLeft","WristLeft","HandLeft",
  "ShoulderRight","ElbowRight","WristRight","HandRight","HipLeft","KneeLeft","AnkleLeft","FootLeft","HipRight","KneeRight","AnkleRight","FootRight",
  "HandTipLeft","ThumbLeft","HandTipRight","ThumbRight"};
final int BJ_HIP_CENTER=0,BJ_SPINE=1,BJ_SHOULDER_CENTER=2,BJ_HEAD=3,BJ_SHOULDER_LEFT=4,BJ_ELBOW_LEFT=5,BJ_WRIST_LEFT=6,BJ_HAND_LEFT=7,
  BJ_SHOULDER_RIGHT=8,BJ_ELBOW_RIGHT=9,BJ_WRIST_RIGHT=10,BJ_HAND_RIGHT=11,BJ_HIP_LEFT=12,BJ_KNEE_LEFT=13,BJ_ANKLE_LEFT=14,BJ_FOOT_LEFT=15,
  BJ_HIP_RIGHT=16,BJ_KNEE_RIGHT=17,BJ_ANKLE_RIGHT=18,BJ_FOOT_RIGHT=19,BJ_HAND_TIP_LEFT=20,BJ_THUMB_LEFT=21,BJ_HAND_TIP_RIGHT=22,BJ_THUMB_RIGHT=23;

// Immutable body snapshot. Positions are metres in Studio camera space
// (+X image right = user's LEFT when facing the sensor, +Y down, +Z away).
final class BodyFrame {
  final String deviceId;final long monotonicMs,inputMs,frameNumber,trackingId;final boolean tracked;final float confidence;
  final boolean floorValid;final float floorD; // floor plane: up·p + floorD = height above floor (valid only when floorValid)
  private final float[] xyz,conf,up;private final int[] states;
  BodyFrame(String deviceId,long monotonicMs,long inputMs,long frameNumber,long trackingId,boolean tracked,float confidence,
    float[] xyz,float[] conf,int[] states,float[] up,boolean floorValid,float floorD){
    this.deviceId=deviceId==null?"":deviceId;this.monotonicMs=monotonicMs;this.inputMs=inputMs;this.frameNumber=frameNumber;this.trackingId=trackingId;
    this.tracked=tracked;this.confidence=confidence;this.xyz=xyz.clone();this.conf=conf.clone();this.states=states.clone();
    this.up=up==null?null:up.clone();this.floorValid=floorValid&&up!=null;this.floorD=floorD;
  }
  int jointCount(){return conf.length;}
  String jointName(int i){return BODY_FRAME_JOINTS[i];}
  float x(int i){return xyz[i*3];}float y(int i){return xyz[i*3+1];}float z(int i){return xyz[i*3+2];}
  float confidence(int i){return conf[i];}
  int state(int i){return states[i];}
  boolean jointTracked(int i){return i>=0&&i<conf.length&&states[i]>SkeletonJoint3D.LOST&&conf[i]>0;}
  PVector position(int i){return new PVector(xyz[i*3],xyz[i*3+1],xyz[i*3+2]);}
  float[] upVector(){return up==null?null:up.clone();}
}

BodyFrame bodyFrameFromPose(String deviceId,SkeletonPose3D s,long frameNumber,long inputMs,long nowMs,PVector up,boolean floorValid,float floorD){
  int n=BODY_FRAME_JOINTS.length;float[] xyz=new float[n*3],conf=new float[n];int[] st=new int[n];
  if(s!=null){
    SkeletonJoint3D[] j={s.hipCenter,s.spine,s.shoulderCenter,s.head,s.leftShoulder,s.leftElbow,s.leftWrist,s.leftHand,s.rightShoulder,s.rightElbow,s.rightWrist,s.rightHand,
      s.leftHip,s.leftKnee,s.leftAnkle,s.leftFoot,s.rightHip,s.rightKnee,s.rightAnkle,s.rightFoot,
      firstTracked(s.leftHandTip,s.leftHandDetail==null?null:s.leftHandDetail.middleTip()),firstTracked(s.leftThumb,s.leftHandDetail==null?null:s.leftHandDetail.thumbTip()),
      firstTracked(s.rightHandTip,s.rightHandDetail==null?null:s.rightHandDetail.middleTip()),firstTracked(s.rightThumb,s.rightHandDetail==null?null:s.rightHandDetail.thumbTip())};
    for(int i=0;i<n;i++){SkeletonJoint3D q=j[i];if(q==null||q.world==null)continue;
      if(!Float.isFinite(q.world.x)||!Float.isFinite(q.world.y)||!Float.isFinite(q.world.z))continue;
      xyz[i*3]=q.world.x;xyz[i*3+1]=q.world.y;xyz[i*3+2]=q.world.z;conf[i]=q.confidence;st[i]=q.state;}
  }
  float[] u=null;if(up!=null&&up.magSq()>1e-8f){PVector c=up.copy().normalize();u=new float[]{c.x,c.y,c.z};}
  return new BodyFrame(deviceId,nowMs,inputMs,frameNumber,s==null?0:s.trackingId,s!=null&&s.tracked,s==null?0:s.confidence,xyz,conf,st,u,floorValid,floorD);
}
SkeletonJoint3D firstTracked(SkeletonJoint3D a,SkeletonJoint3D b){if(a!=null&&a.tracked())return a;if(b!=null&&b.tracked())return b;return a;}

// Latest-only mailbox with its own consumer thread. offer() never blocks.
class LatestMailbox<T> implements Closeable {
  final String role;final java.util.function.Consumer<T> consumer;final Object lock=new Object();
  T pending=null;boolean open=true;Thread worker;
  volatile long offered=0,delivered=0,dropped=0;volatile String lastError="";
  LatestMailbox(String role,java.util.function.Consumer<T> consumer){
    if(consumer==null)throw new IllegalArgumentException("consumer");this.role=role;this.consumer=consumer;
    worker=studio.services.workers.start(role,new Runnable(){public void run(){loop();}});
  }
  boolean offer(T value){if(value==null)return false;synchronized(lock){if(!open)return false;if(pending!=null)dropped++;pending=value;offered++;lock.notifyAll();}return true;}
  boolean isOpen(){synchronized(lock){return open;}}
  void loop(){
    while(true){T value;
      synchronized(lock){while(open&&pending==null){try{lock.wait();}catch(InterruptedException e){if(!open)return;}}
        if(!open)return;value=pending;pending=null;}
      try{consumer.accept(value);delivered++;}
      catch(Throwable e){rethrowFatalPluginError(e);lastError=safeStudioMessage(e);println("["+role+"] consumer warning: "+lastError);}
    }
  }
  public void close(){close(0);}
  void close(long joinMs){Thread t;synchronized(lock){open=false;pending=null;lock.notifyAll();t=worker;}
    if(joinMs>0&&t!=null&&t!=Thread.currentThread()){try{t.join(joinMs);}catch(InterruptedException e){Thread.currentThread().interrupt();}}}
}

class BodyTrackingOptions {
  String role="Body",logLabel="Body tracking";int workerJoinMs=2200,streamStaleMs=1800,previewHz=15;
  BodyTrackingOptions(){}
  BodyTrackingOptions(String role,String logLabel,int workerJoinMs,int streamStaleMs,int previewHz){this.role=role;this.logLabel=logLabel;
    this.workerJoinMs=workerJoinMs;this.streamStaleMs=streamStaleMs;this.previewHz=previewHz;}
}

class BodyVisionSnapshot {
  final DepthFrame depthFrame;final RawRgbFrame rgbFrame;final InfraredFrame infraredFrame;final long depthTickMs,sequence,arrivalMs;
  BodyVisionSnapshot(DepthFrame depth,InfraredFrame infrared,RawRgbFrame rgb,long arrivalMs){
    depthFrame=depth;rgbFrame=rgb;this.infraredFrame=infrared;depthTickMs=depth==null?0:depth.timestampUs/1000L;
    sequence=depth==null?-1:depth.frameNumber;this.arrivalMs=depth!=null&&depth.arrivalMs>0?depth.arrivalMs:arrivalMs;
  }
  long key(){return sequence;}
}
class BodyProcessedFrame {
  long frameNumber=-1,arrivalMs,publishedMs;
  SkeletonPose3D skeleton;
  PointCloud bodyCloud;
  BodyFrame body;
  BodyPreview color;
  boolean fresh(long now,int budget){return now>=arrivalMs&&now-arrivalMs<=budget;}
  // Source liveness and the interval between completed poses are independent of RGB pairing.
  boolean presentable(long now,int sourceTimeout,int poseTimeout){
    return fresh(now,sourceTimeout)&&publishedMs>=arrivalMs&&now>=publishedMs&&now-publishedMs<=poseTimeout;
  }
}

// A single replaceable pending input. Only this worker owns the inference buffers.
class BodyFrameProcessor {
  final BodyTrackingSession owner;final BodyTrackingOptions cfg;final SkeletonProcessingSession skeletonSession;final Object lock=new Object();
  volatile boolean running=false;volatile long runGeneration=0;volatile BodyProcessedFrame published=null;
  Thread worker;BodyVisionSnapshot pending=null;
  volatile long processedFrames=0,dropped=0,epoch=0;
  volatile String failure="";

  BodyFrameProcessor(BodyTrackingSession owner,BodyTrackingOptions cfg,SkeletonProcessingSession skeletonSession){this.owner=owner;this.cfg=cfg;
    this.skeletonSession=skeletonSession;}
  void start(){
    synchronized(lock){
      if(running)return;
      if(worker!=null&&worker.isAlive())throw new IllegalStateException("Tracking worker is stopping");
      skeletonSession.model.startHands();
      running=true;pending=null;published=null;failure="";
      long generation=++runGeneration;
      worker=studio.services.workers.start(cfg.role+"-Pose",()->loop(generation));
    }
  }
  void requestStop(){
    synchronized(lock){
      running=false;runGeneration++;pending=null;published=null;
      lock.notifyAll();
      if(worker!=null&&worker!=Thread.currentThread())worker.interrupt();
    }
  }
  void stop(){
    requestStop();
    Thread t=worker;
    if(t!=null&&t!=Thread.currentThread()){
      try{t.join(cfg.workerJoinMs);}
      catch(InterruptedException e){Thread.currentThread().interrupt();}
    }
    skeletonSession.model.stopHands();
  }
  void submit(BodyVisionSnapshot frame){
    if(frame==null||frame.depthFrame==null||frame.depthFrame.depth==null)return;
    synchronized(lock){
      if(!running)return;
      if(pending!=null)dropped++;
      pending=frame;lock.notifyAll();
    }
  }
  BodyProcessedFrame latest(){return published;}
  void clearPublished(){synchronized(lock){epoch++;pending=null;published=null;}}
  BodyProcessedFrame solve(BodyVisionSnapshot f){
    long tick=f.depthTickMs>0?f.depthTickMs:f.arrivalMs;
    SkeletonModuleFrame solved=skeletonSession.process(f.depthFrame,f.infraredFrame,f.rgbFrame,tick);
    BodyProcessedFrame out=new BodyProcessedFrame();
    out.arrivalMs=f.arrivalMs;out.frameNumber=f.key();
    out.skeleton=solved.pose;out.bodyCloud=solved.bodyCloud;
    if(f.rgbFrame!=null&&solved.pose!=null&&solved.pose.tracked&&skeletonSession.cfg.syncPreviewMs>0
        &&out.fresh(millis64(),skeletonSession.cfg.syncPreviewMs)){
      int[] pixels=f.rgbFrame.trackingPixels(owner.rgbd.source);
      if(pixels!=null)out.color=new BodyPreview(pixels,f.rgbFrame.width,f.rgbFrame.height,false);
    }
    if(owner.hasSubscribers()){
      SkeletonFloorModel floor=skeletonSession.floorModel();
      PVector up=floor==null?null:floor.upVector();
      out.body=bodyFrameFromPose(owner.deviceId,solved.pose,f.key(),f.arrivalMs,millis64(),up,
        floor!=null&&floor.valid,floor==null?0:floor.d);
    }
    return out;
  }
  void loop(long generation){
    while(true){
      BodyVisionSnapshot frame;
      long selected;
      synchronized(lock){
        while(running&&generation==runGeneration&&pending==null){
          try{lock.wait();}
          catch(InterruptedException e){if(!running||generation!=runGeneration)return;}
        }
        if(!running||generation!=runGeneration)return;
        frame=pending;selected=epoch;pending=null;
      }
      try{
        BodyProcessedFrame out=solve(frame);
        synchronized(lock){
          if(generation!=runGeneration||selected!=epoch)continue;
          out.publishedMs=millis64();
          if(!out.fresh(out.publishedMs,cfg.streamStaleMs)){dropped++;continue;}
          published=out;processedFrames++;failure="";
          if(out.body!=null)owner.publish(out.body);
        }
      }catch(Exception e){
        if(generation==runGeneration){
          failure=safeStudioMessage(e);
          println(cfg.logLabel+" 3D processor warning: "+failure);
        }
      }
    }
  }
}

// Publish images on input, independently of slow body or hand inference.
class BodyPreview {
  final int[] pixels;final int width,height;
  final boolean reusable;
  BodyPreview(int[] pixels,int w,int h){this(pixels,w,h,true);}
  BodyPreview(int[] pixels,int w,int h,boolean reusable){
    this.pixels=pixels;width=w;height=h;this.reusable=reusable;
  }
}
class BodyPreviewStream {
  final java.util.concurrent.atomic.AtomicReference<BodyPreview> pending=new java.util.concurrent.atomic.AtomicReference<>();
  // Only retired buffers may be reused. A polled frame belongs exclusively
  // to the renderer until the pixel copy has finished.
  final java.util.concurrent.atomic.AtomicReference<int[]> spare=new java.util.concurrent.atomic.AtomicReference<>();
  int[] acquire(int n){
    int[] a=spare.getAndSet(null);
    return a!=null&&a.length==n?a:new int[n];
  }
  void publish(BodyPreview next){
    BodyPreview old=pending.getAndSet(next);
    if(old!=null&&old.reusable)spare.set(old.pixels);
  }
  PImage updateImage(PImage image){return drawFrame(image,poll());}
  PImage drawFrame(PImage image,BodyPreview frame){
    if(frame==null)return image;
    try{
      if(image==null||image.width!=frame.width||image.height!=frame.height)
        image=createImage(frame.width,frame.height,RGB);
      image.loadPixels();arrayCopy(frame.pixels,image.pixels);image.updatePixels();
      return image;
    }finally{if(frame.reusable)spare.set(frame.pixels);}
  }
  double nextPreviewMs=-1;
  BodyPreview poll(){return pending.getAndSet(null);}
  void submit(BodyVisionSnapshot f,RgbdSession rgbd,int hz){
    double period=1000.0/max(1,hz);
    if(f.arrivalMs+0.5<nextPreviewMs)return;
    RawRgbFrame rgb=f.rgbFrame;
    if(rgb!=null){
      int[] pixels=rgb.trackingPixels(rgbd.source);
      if(pixels==null)return;
      publish(new BodyPreview(pixels,rgb.width,rgb.height,false));
    }else{
      int[] pixels=metricDepthPreview(f.depthFrame);
      if(pixels==null)return;
      publish(new BodyPreview(pixels,f.depthFrame.width,f.depthFrame.height));
    }
    nextPreviewMs=nextPreviewMs<0||f.arrivalMs-nextPreviewMs>=period?f.arrivalMs+period:nextPreviewMs+period;
  }
  int[] metricDepthPreview(DepthFrame frame){
    if(frame==null||frame.depth==null||frame.width<=0||frame.height<=0)return null;
    if((long)frame.width*frame.height>frame.depth.length)return null;
    int[] out=acquire(frame.width*frame.height);
    for(int i=0;i<out.length;i++)out[i]=MetricPreviewColors.rgb[frame.depth[i]&0xffff];
    return out;
  }
}

// Shared tracking input worker for RGB-D and depth-only inference.
class BodyTrackingRuntime {
  final BodyTrackingOptions cfg;final RgbdSession rgbd;final BodyFrameProcessor processor;
  final Object lock=new Object();volatile boolean running=false;volatile long runGeneration=0;
  volatile long lastInputMs=0;Thread connectionWorker;long lastSubmitted=-1,lastPairSubmitted=-1;
  volatile BodyPreviewStream preview=new BodyPreviewStream();
  BodyTrackingRuntime(BodyTrackingOptions c,RgbdSession s,BodyFrameProcessor p){cfg=c;
    rgbd=s;processor=p;}
  void start(){synchronized(lock){if(running)return;running=true;final long generation=++runGeneration;
      lastInputMs=millis64();lastSubmitted=-1;lastPairSubmitted=-1;preview=new BodyPreviewStream();rgbd.start();processor.start();connectionWorker=studio.services.workers.start(cfg.role+"-Tracking",new Runnable(){
        public void run(){connectionLoop(generation);}});}}
  void requestStop(){Thread t;synchronized(lock){running=false;++runGeneration;t=connectionWorker;}if(t!=null&&t!=Thread.currentThread())t.interrupt();
    processor.requestStop();rgbd.requestStop(true);}
  void stop(boolean keepRgbd){Thread t;synchronized(lock){running=false;++runGeneration;
      t=connectionWorker;connectionWorker=null;}if(t!=null&&t!=Thread.currentThread()){t.interrupt();
      try{t.join(cfg.workerJoinMs);}catch(InterruptedException e){Thread.currentThread().interrupt();
        }}processor.stop();if(!keepRgbd)rgbd.stop(true);else rgbd.clearConsumerPairs();
    }
  boolean streamsLive(){return rgbd.streamsLive(cfg.streamStaleMs) && (!processor.skeletonSession.cfg.usesRgb() || rgbd.colorStreamLive(cfg.streamStaleMs));}
  void connectionLoop(long generation){
    RawRgbFrame shown=null;
    boolean paired=processor.skeletonSession.cfg.usesRgb();
    BodyPreviewStream stream=preview;
    try(LatestMailbox<BodyVisionSnapshot> display=new LatestMailbox<>(cfg.role+"-Preview",
        input->stream.submit(input,rgbd,cfg.previewHz))){
    while(running&&generation==runGeneration){
      try{
        rgbd.updateLiveness();
        if(!running||generation!=runGeneration)return;
        if(paired){
          // Show live color even before the first depth packet. Only paired data with usable depth enters 3D inference.
          RawRgbFrame rgb=rgbd.source.latestPreviewRgb;
          if(rgb!=shown){
            shown=rgb;
            if(rgb!=null&&!processor.owner.synchronizedColor(processor.latest(),millis64()))
              display.offer(new BodyVisionSnapshot(null,null,rgb,millis64()));
          }
          RgbdFramePair pair=rgbd.latestRgbdPairAfter(lastPairSubmitted);
          if(pair!=null){
            lastPairSubmitted=pair.sequence;
            if(pair.depth!=null&&pair.rgb!=null&&pair.depth.plausibleCount>0){
              lastInputMs=millis64();
              processor.submit(new BodyVisionSnapshot(pair.depth,null,pair.rgb,lastInputMs));
            }
          }
        }else{
          DepthFrame depth=rgbd.latestDepthAfter(lastSubmitted);
          if(depth!=null){
            lastSubmitted=depth.frameNumber;
            if(depth.plausibleCount>0){
              lastInputMs=millis64();
              BodyVisionSnapshot input=new BodyVisionSnapshot(depth,null,null,lastInputMs);
              processor.submit(input);display.offer(input);
            }
          }
        }
        rgbd.source.awaitInput(paired,paired?lastPairSubmitted:lastSubmitted,shown,50);
      }catch(InterruptedException e){if(!running||generation!=runGeneration)return;
        Thread.currentThread().interrupt();return;}catch(Exception e){if(running&&generation==runGeneration)println(cfg.logLabel+" tracking warning: "+safeStudioMessage(e));
        }}}
  }
}

class BodyTrackingSession {
  final BodyTrackingOptions cfg;final RgbdSession rgbd;final SkeletonProcessingSession skeleton;
  final BodyFrameProcessor processor;final BodyTrackingRuntime runtime;
  final CopyOnWriteArrayList<LatestMailbox<BodyFrame>> subscribers=new CopyOnWriteArrayList<LatestMailbox<BodyFrame>>();
  volatile String deviceId;volatile boolean active=false;

  BodyTrackingSession(BodyTrackingOptions cfg,RgbdSession rgbd,SkeletonProcessingSession skeleton,String deviceId){
    if(rgbd==null||skeleton==null)throw new IllegalArgumentException("body tracking dependencies");
    this.cfg=cfg==null?new BodyTrackingOptions():cfg;this.rgbd=rgbd;this.skeleton=skeleton;this.deviceId=deviceId==null?"":deviceId;
    rates=new PipelineRates(this.cfg.role);
    processor=new BodyFrameProcessor(this,this.cfg,skeleton);
    // Select RGB-D for RGB inference and depth-only for metric-depth inference.
    rgbd.setHqColorRequested(false);rgbd.setDepthOnlyRequested(!skeleton.cfg.usesRgb());
    runtime=new BodyTrackingRuntime(this.cfg,rgbd,processor);
  }
  // Tab activation resets inference and selects the configured input stream.
  void activate(){if(skeleton.model.session==null)skeleton.model.load();skeleton.reset();rgbd.setHqColorRequested(false);rgbd.setDepthOnlyRequested(!skeleton.cfg.usesRgb());active=true;runtime.start();}
  // The module lifecycle worker releases the reader first, then drains local inference.
  void requestStop(){
    active=false;runtime.requestStop();processor.stop();displayed=null;
  }
  void stop(boolean keepRgbd){
    active=false;runtime.stop(keepRgbd);displayed=null;
  }
  void close(){stop(false);skeleton.model.close();for(LatestMailbox<BodyFrame> m:subscribers)m.close();subscribers.clear();}
  boolean usesRgb(){return skeleton.cfg.usesRgb();}
  boolean streamsLive(){return runtime.streamsLive();}
  boolean running(){return runtime.running;}
  final PipelineRates rates;
  BodyProcessedFrame displayed;
  boolean synchronizedColor(BodyProcessedFrame p,long now){
    return p!=null&&p.color!=null&&skeleton.cfg.syncPreviewMs>0&&p.fresh(now,skeleton.cfg.syncPreviewMs);
  }
  BodyProcessedFrame latest(){
    BodyProcessedFrame p=processor.latest();
    return p!=null&&p.presentable(millis64(),cfg.streamStaleMs,skeleton.cfg.poseHoldMs)?p:null;
  }
  String warning(){
    if(!processor.failure.isEmpty())return processor.failure;
    String hand=skeleton.model.rgbHandStatus;
    if(usesRgb()&&skeleton.cfg.handsEnabled&&!"ready".equals(hand))return hand;
    return "";
  }
  PImage updatePreview(PImage image,BodyProcessedFrame frame){
    long now=millis64();
    SynSkeletonOnnxTracker model=skeleton.model;
    boolean paired=synchronizedColor(frame,now);
    boolean tracked=frame!=null&&frame.skeleton!=null&&frame.skeleton.tracked;
    LatestMailbox<SynSkeletonOnnxTracker.HandJob> hands=model.handWorker;
    rates.render(rgbd.source.depthFrames,processor.processedFrames,processor.dropped,
      !warning().isEmpty()?"ERROR":paired?"PAIRED":tracked?"TRACKED_LIVE":"LIVE",
      "module="+cfg.role+" inference_ms="+round(model.inferenceMs)+" age_ms="+(frame==null?-1:now-frame.arrivalMs)
      +" solve_ms="+(frame==null?-1:frame.publishedMs-frame.arrivalMs)
      +" hand_ms="+model.handMs+" hand_drops="+(hands==null?0:hands.dropped)
      +" hands="+model.handDetections+" hand_runs="+model.handCalls+" hand_state="+model.rgbHandStatus);
    if(!paired){displayed=null;return runtime.preview.updateImage(image);}
    runtime.preview.poll();
    if(displayed==frame&&image!=null)return image;
    displayed=frame;
    return runtime.preview.drawFrame(image,frame.color);
  }
  void clearPublished(){processor.clearPublished();runtime.preview=new BodyPreviewStream();}
  void clearConsumerPairs(){rgbd.clearConsumerPairs();}
  void reset(){skeleton.reset();}
  String statusReason(){return skeleton.statusReason();}
  long lastInputMs(){return runtime.lastInputMs;}
  void selectDevice(KinectDevice device){rgbd.selectDevice(device,true);skeleton.reset();deviceId=device==null?"":device.registryKey();}
  void requestReconnect(String reason,boolean force){rgbd.requestReconnect(reason,force);}
  boolean hasSubscribers(){return !subscribers.isEmpty();}
  LatestMailbox<BodyFrame> subscribe(String role,java.util.function.Consumer<BodyFrame> consumer){
    LatestMailbox<BodyFrame> box=new LatestMailbox<BodyFrame>(role,consumer);subscribers.add(box);return box;}
  void unsubscribe(LatestMailbox<BodyFrame> box){if(box==null)return;subscribers.remove(box);box.close();}
  void publish(BodyFrame frame){for(LatestMailbox<BodyFrame> box:subscribers){if(!box.offer(frame)&&!box.isOpen())subscribers.remove(box);}}
}

// ---------------------------------------------------------------------------
// Reusable presentation block: metric depth preview + body-centric 3D skeleton
// view shared by Interactivity, Motion Capture and any future Body3D frontend.
interface BodyPreviewOverlay {void draw(BodySkeletonPreview view,SkeletonPose3D s,SkeletonJoint3D root,float cx,float cy,float sc,float yaw,float pitch,float x,float y,float w,float h);}

// Pure presentation transform shared by every Body3D frontend.  Tracking stays in
// calibrated Kinect camera space; this frame only decides how that metric body is
// fitted into a rectangular UI viewport.
class BodyViewFrame {
  boolean valid=false;final PVector origin=new PVector();
  float cx,cy,scale,yaw,pitch,x,y,w,h,left,top,right,bottom;
  boolean contains(float sx,float sy,float inset){return valid&&sx>=left+inset&&sx<=right-inset&&sy>=top+inset&&sy<=bottom-inset;}
  boolean segmentMayIntersect(PVector a,PVector b,float inset){
    if(!valid||a==null||b==null)return false;float l=left+inset,r=right-inset,t=top+inset,bt=bottom-inset;
    if(a.x<l&&b.x<l)return false;if(a.x>r&&b.x>r)return false;if(a.y<t&&b.y<t)return false;if(a.y>bt&&b.y>bt)return false;return true;
  }
  PVector clamp(PVector p,float inset){if(p==null)return null;float l=left+inset,r=right-inset,t=top+inset,b=bottom-inset;
    return new PVector(constrain(p.x,l,r),constrain(p.y,t,b),p.z);}
}

class BodySkeletonPreview {
  BodyViewFrame activeView=null;
  float bodyViewYSign=-1.0f;
  float fixedHeightM=2.10f,fixedWidthM=2.10f,targetOccupancy=.84f,armOccupancy=.86f,centerYOffsetM=-.03f,referenceDistanceM=1.10f;
  BodySkeletonPreview configure(float fixedH,float fixedW,float targetOcc,float armOcc,float centerY,float refDist){
    fixedHeightM=fixedH;fixedWidthM=fixedW;targetOccupancy=targetOcc;armOccupancy=armOcc;centerYOffsetM=centerY;referenceDistanceM=refDist;return this;}
  void reset(){activeView=null;}

  void drawDepth(PImage img,String label,String waiting,float x,float y,float w,float h){
    fill(0xFF11151A);rect(x,y,w,h,10);
    fill(0xFFAAB6C2);studioText(STUDIO_FONT_TINY,true);textAlign(LEFT,TOP);
    text(label,x+10,y+8);
    if(img!=null){
      float[] vr=imageRect(img,x,y,w,h);
      // Presentation uses the sensor-facing image orientation.
      image(img,vr[0],vr[1],vr[2],vr[3]);
    }else{fill(0xFFAAB6C2);textAlign(CENTER,CENTER);studioText(STUDIO_FONT_BODY,false);
      text(ellipsizeToWidth(waiting,w-20),x+w/2,y+h/2);}
    textAlign(LEFT,BASELINE);
  }
  float[] imageRect(PImage img,float x,float y,float w,float h){float sc=min(w/img.width,h/img.height),dw=img.width*sc,dh=img.height*sc;
    return new float[]{x+(w-dw)/2,y+(h-dh)/2,dw,dh};}

  // Computes the exact transform later used for cloud, bones, joints and overlays.
  // Keeping this as a separate method lets the benchmark exercise the same framing
  // code without needing to render pixels.
  BodyViewFrame prepareFrame(SkeletonPose3D s,PointCloud cloud,float x,float y,float w,float h){
    BodyViewFrame out=new BodyViewFrame();out.x=x;out.y=y;out.w=w;out.h=h;out.left=x;out.top=y;out.right=x+w;out.bottom=y+h;
    PVector origin=s!=null&&s.tracked?(s.viewCenter!=null?s.viewCenter:s.torsoCenter()):null;
    if(origin==null||w<8||h<8){activeView=null;return out;}
    // Orthographic scale depends only on panel geometry and the configured
    // metric field. A disappearing extremity cannot pan or resize the cloud.
    out.valid=true;
    out.origin.set(origin);
    out.origin.y+=.18f;
    out.scale=min(h*targetOccupancy/fixedHeightM,w*armOccupancy/fixedWidthM);
    out.cx=x+w*.5f;
    out.cy=y+h*.5f-centerYOffsetM*out.scale;
    out.yaw=-.30f;out.pitch=.08f;
    activeView=out;
    return out;
  }
  boolean plausibleBodyPoint(PVector q,PVector origin){if(q==null||origin==null||!Float.isFinite(q.x)||!Float.isFinite(q.y)||!Float.isFinite(q.z)||q.z<=0)return false;
    return abs(q.x-origin.x)<=1.35f&&abs(q.y-origin.y)<=1.45f&&abs(q.z-origin.z)<=1.20f;}

  void draw(SkeletonPose3D s,PointCloud cloud,ModuleI18n i18n,float x,float y,float w,float h,BodyPreviewOverlay overlay){
    fill(0xFF0B1117);rect(x,y,w,h,10);pushStyle();clip(x,y,w,h);
    fill(0xFFAAB6C2);studioText(STUDIO_FONT_TINY,false);textAlign(LEFT,TOP);text("3D",x+10,y+8);
    BodyViewFrame vf=prepareFrame(s,cloud,x,y,w,h);
    if(!vf.valid){reset();fill(0xFF81909D);textAlign(CENTER,CENTER);studioText(STUDIO_FONT_SMALL,false);text("Waiting for a tracked 3D skeleton",x+w*.5f,y+h*.5f);noClip();popStyle();return;}
    SkeletonJoint3D root=new SkeletonJoint3D("viewport_anchor");root.world.set(vf.origin);root.confidence=1.0f;root.state=SkeletonJoint3D.TRACKED;
    float yaw=vf.yaw,pitch=vf.pitch,scale=vf.scale,cx=vf.cx,cy=vf.cy;
    // Full-FOV metric point cloud and skeleton share one body-centric metric frame.
    drawPointCloud3D(cloud,root,cx,cy,scale,yaw,pitch);
    // Ground/depth guides remain useful after re-centering because absolute Z is
    // still published by the ruler and all downstream BodyFrame consumers.
    stroke(0xFF263541);strokeWeight(1);for(int k=-2;k<=2;k++){float gx=k*.25f;PVector a=project3DPoint(gx,.72f,-.55f,cx,cy,scale,yaw,pitch);PVector b=project3DPoint(gx,.72f,.55f,cx,cy,scale,yaw,pitch);safeLine(a,b);}
    for(int k=-2;k<=2;k++){float gz=k*.25f;PVector a=project3DPoint(-.55f,.72f,gz,cx,cy,scale,yaw,pitch);PVector b=project3DPoint(.55f,.72f,gz,cx,cy,scale,yaw,pitch);safeLine(a,b);}
    drawBodyBones3D(s,root,cx,cy,scale,yaw,pitch,0xFF101820,max(5.0f,7.0f*studioUiScale()));
    drawBodyBones3D(s,root,cx,cy,scale,yaw,pitch,0xFF58C7F3,max(2.0f,3.2f*studioUiScale()));
    for(SkeletonJoint3D j:bodyJoints(s))jointNode3D(j,root,cx,cy,scale,yaw,pitch);
    if(s.head.tracked())jointNode3D(s.head,root,cx,cy,scale,yaw,pitch);
    drawDetailedHand3D(s.leftHandDetail,root,cx,cy,scale,yaw,pitch);drawDetailedHand3D(s.rightHandDetail,root,cx,cy,scale,yaw,pitch);
    if(overlay!=null)overlay.draw(this,s,root,cx,cy,scale,yaw,pitch,x,y,w,h);
    fill(0xFFAAB6C2);studioText(STUDIO_FONT_TINY,false);textAlign(RIGHT,TOP);text(String.format(Locale.US,"Z %.2f m",s.meanDepthM),x+w-10,y+8);
    textAlign(LEFT,TOP);text((i18n==null?s.posture:i18n.tr("posture."+s.posture))+"  "+round(s.postureConfidence*100)+"%",x+10,y+24);
    float rx=x+w-16,top=y+34,bottom=y+h-18;stroke(0xFF435563);line(rx,top,rx,bottom);
    float refZn=constrain((referenceDistanceM-.5f)/3.5f,0,1),refRy=lerp(top,bottom,refZn);stroke(0xFF5B7180);line(rx-6,refRy,rx+6,refRy);
    float zn=constrain((s.meanDepthM-.5f)/3.5f,0,1),ry=lerp(top,bottom,zn);noStroke();fill(0xFFFFB54A);ellipse(rx,ry,8,8);
    noClip();popStyle();activeView=null;textAlign(LEFT,BASELINE);
  }
  PVector project3DLocal(float lx,float ly,float lz,float yaw,float pitch){float dx=-lx,dy=bodyViewYSign*ly,dz=lz,c=cos(yaw),sn=sin(yaw),x1=dx*c-dz*sn,z1=dx*sn+dz*c;
    float cp=cos(pitch),sp=sin(pitch),y1=dy*cp-z1*sp,z2=dy*sp+z1*cp;return new PVector(x1,y1,z2);}
  PVector project3DPoint(float lx,float ly,float lz,float cx,float cy,float sc,float yaw,float pitch){PVector p=project3DLocal(lx,ly,lz,yaw,pitch);return new PVector(cx+p.x*sc,cy-p.y*sc,p.z);}
  PVector project3DJoint(SkeletonJoint3D j,SkeletonJoint3D root,float cx,float cy,float sc,float yaw,float pitch){return project3DPoint(j.world.x-root.world.x,j.world.y-root.world.y,j.world.z-root.world.z,cx,cy,sc,yaw,pitch);}
  PVector clampToViewport(PVector p,float inset){return activeView==null?p:activeView.clamp(p,inset);}
  boolean insideViewport(PVector p,float inset){return activeView==null||activeView.contains(p.x,p.y,inset);}
  void safeLine(PVector a,PVector b){if(a==null||b==null)return;if(activeView==null||activeView.segmentMayIntersect(a,b,1))line(a.x,a.y,b.x,b.y);}

  // Each finger has four landmarks after the common wrist (index zero).
  void drawDetailedHand3D(SkeletonHand3D hand,SkeletonJoint3D root,float cx,float cy,float sc,float yaw,float pitch){
    if(hand==null||root==null||!root.tracked()||!hand.handTracked())return;
    int accent=0xFFFFB54A;
    float dot=max(3,4*studioUiScale());
    float lineWidth=max(1.4f,1.9f*studioUiScale());
    for(int i=1;i<hand.landmarks.length;i++){
      SkeletonJoint3D end=hand.landmarks[i];
      SkeletonJoint3D start=(i-1)%4==0?hand.wrist():hand.landmarks[i-1];
      if(!start.tracked()&&((i-1)%4==0))start=hand.palm;
      if(!start.tracked()||!end.tracked()||PVector.dist(start.world,end.world)>.16f)continue;
      PVector a=project3DJoint(start,root,cx,cy,sc,yaw,pitch);
      PVector b=project3DJoint(end,root,cx,cy,sc,yaw,pitch);
      stroke(0xFF101820);strokeWeight(lineWidth+2);safeLine(a,b);
      stroke(accent);strokeWeight(lineWidth);safeLine(a,b);
    }
    stroke(0xFF101820);strokeWeight(1);
    for(int i=0;i<hand.landmarks.length;i++){
      SkeletonJoint3D j=hand.landmarks[i];
      if(!j.tracked())continue;
      PVector p=project3DJoint(j,root,cx,cy,sc,yaw,pitch);
      float size=i>0&&i%4==0?dot*1.45f:dot;
      fill(accent);
      if(insideViewport(p,size*.5f))ellipse(p.x,p.y,size,size);
    }
    if(hand.palm.tracked()){
      PVector p=project3DJoint(hand.palm,root,cx,cy,sc,yaw,pitch);
      noFill();stroke(accent);strokeWeight(lineWidth);
      if(insideViewport(p,dot))ellipse(p.x,p.y,dot*2,dot*2);
    }
    noStroke();
  }
  void drawPointCloud3D(PointCloud cloud,SkeletonJoint3D root,float cx,float cy,float sc,float yaw,float pitch){
    if(cloud==null||cloud.points==null||root==null||!root.tracked())return;stroke(0xFF58C7F3,92);strokeWeight(max(1.0f,1.45f*studioUiScale()));
    int stride=max(1,(cloud.points.size()+8999)/9000);beginShape(POINTS);for(int i=0;i<cloud.points.size();i+=stride){PVector q=cloud.points.get(i);if(q==null||!plausibleBodyPoint(q,root.world))continue;
      PVector p=project3DPoint(q.x-root.world.x,q.y-root.world.y,q.z-root.world.z,cx,cy,sc,yaw,pitch);if(insideViewport(p,1))vertex(p.x,p.y);}
    endShape();
  }
  void drawBodyBones3D(SkeletonPose3D s,SkeletonJoint3D root,float cx,float cy,float sc,float yaw,float pitch,int color,float weight){stroke(color,s.tracked?235:150);strokeWeight(weight);strokeCap(ROUND);
    bone3D(s.head,s.shoulderCenter,root,cx,cy,sc,yaw,pitch);bone3D(s.shoulderCenter,s.spine,root,cx,cy,sc,yaw,pitch);bone3D(s.spine,s.hipCenter,root,cx,cy,sc,yaw,pitch);
    bone3D(s.leftShoulder,s.rightShoulder,root,cx,cy,sc,yaw,pitch);bone3D(s.shoulderCenter,s.leftShoulder,root,cx,cy,sc,yaw,pitch);bone3D(s.shoulderCenter,s.rightShoulder,root,cx,cy,sc,yaw,pitch);
    bone3D(s.leftShoulder,s.leftElbow,root,cx,cy,sc,yaw,pitch);bone3D(s.leftElbow,s.leftWrist,root,cx,cy,sc,yaw,pitch);bone3D(s.leftWrist,s.leftHand,root,cx,cy,sc,yaw,pitch);
    bone3D(s.rightShoulder,s.rightElbow,root,cx,cy,sc,yaw,pitch);bone3D(s.rightElbow,s.rightWrist,root,cx,cy,sc,yaw,pitch);bone3D(s.rightWrist,s.rightHand,root,cx,cy,sc,yaw,pitch);
    bone3D(s.hipCenter,s.leftHip,root,cx,cy,sc,yaw,pitch);bone3D(s.hipCenter,s.rightHip,root,cx,cy,sc,yaw,pitch);bone3D(s.leftHip,s.rightHip,root,cx,cy,sc,yaw,pitch);
    if(renderKnees(s)){bone3D(s.leftHip,s.leftKnee,root,cx,cy,sc,yaw,pitch);bone3D(s.rightHip,s.rightKnee,root,cx,cy,sc,yaw,pitch);}
    if(renderLowerLegs(s)){bone3D(s.leftKnee,s.leftAnkle,root,cx,cy,sc,yaw,pitch);bone3D(s.leftAnkle,s.leftFoot,root,cx,cy,sc,yaw,pitch);bone3D(s.rightKnee,s.rightAnkle,root,cx,cy,sc,yaw,pitch);bone3D(s.rightAnkle,s.rightFoot,root,cx,cy,sc,yaw,pitch);}}
  void bone3D(SkeletonJoint3D a,SkeletonJoint3D b,SkeletonJoint3D root,float cx,float cy,float sc,float yaw,float pitch){if(a==null||b==null||!a.tracked()||!b.tracked())return;
    float metric=PVector.dist(a.world,b.world);if(!Float.isFinite(metric)||metric>.82f)return;
    PVector pa=project3DJoint(a,root,cx,cy,sc,yaw,pitch),pb=project3DJoint(b,root,cx,cy,sc,yaw,pitch);safeLine(pa,pb);}
  void jointNode3D(SkeletonJoint3D j,SkeletonJoint3D root,float cx,float cy,float sc,float yaw,float pitch){if(j==null||!j.tracked())return;PVector p=project3DJoint(j,root,cx,cy,sc,yaw,pitch);if(!insideViewport(p,2))return;
    float d=(j.state==2?8:6)*studioUiScale(),depthScale=constrain(1.0f-p.z*.18f,.72f,1.28f);noStroke();fill(j.state==2?0xFFFFB54A:0xFF9AA9B5,j.state==2?245:155);ellipse(p.x,p.y,d*depthScale,d*depthScale);}
  boolean renderLowerLegs(SkeletonPose3D s){return s!=null&&((s.leftKnee!=null&&s.leftKnee.tracked()&&s.leftAnkle!=null&&s.leftAnkle.tracked())||(s.rightKnee!=null&&s.rightKnee.tracked()&&s.rightAnkle!=null&&s.rightAnkle.tracked()));}
  boolean renderKnees(SkeletonPose3D s){return s!=null&&((s.leftKnee!=null&&s.leftKnee.tracked())||(s.rightKnee!=null&&s.rightKnee.tracked()));}
  SkeletonJoint3D[] bodyJoints(SkeletonPose3D s){ArrayList<SkeletonJoint3D> j=new ArrayList<SkeletonJoint3D>();Collections.addAll(j,s.shoulderCenter,s.spine,s.hipCenter,s.leftShoulder,s.rightShoulder,s.leftElbow,
      s.rightElbow,s.leftWrist,s.rightWrist,s.leftHand,s.rightHand,s.leftHip,s.rightHip);if(renderKnees(s))Collections.addAll(j,s.leftKnee,s.rightKnee);
    if(renderLowerLegs(s))Collections.addAll(j,s.leftAnkle,s.rightAnkle,s.leftFoot,s.rightFoot);return j.toArray(new SkeletonJoint3D[j.size()]);}
}
