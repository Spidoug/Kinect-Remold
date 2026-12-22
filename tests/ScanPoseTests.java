import java.util.*;
import java.util.concurrent.*;
import processing.core.PVector;

public class ScanPoseTests extends SynKinectStudio {
  public static void main(String[] args){
    try{new ScanPoseTests().exercise();}catch(Throwable t){t.printStackTrace();System.exit(1);}
    System.exit(0);
  }
  static void check(boolean ok,String label){if(!ok)throw new AssertionError(label);}
  void initializeScannerTypography(){} // Headless, no graphics context.
  volatile boolean inject;
  @Override void processScanFrame(RgbdFramePair pair){
    if(inject){inject=false;throw new IllegalStateException("injected bad frame");}
    super.processScanFrame(pair);
  }
  void idle(ScannerModuleState s)throws Exception{
    long end=captureClock()+5000;
    synchronized(s.reconstructionQueueLock){
      while(s.resetBusy||s.reconstructionBusy||!s.reconstructionQueue.isEmpty()){
        check(captureClock()<end,"scanner timed out "+s.status);
        s.reconstructionQueueLock.wait(50);
      }
    }
  }
  RgbdFramePair pair(int n,int w,int h,short[] pixels,RawRgbFrame rgb){
    DepthFrame d=new DepthFrame();d.width=w;d.height=h;d.depth=pixels;
    d.frameNumber=n;d.frameId=n;d.timestampUs=33333L*n;
    d.validCount=d.plausibleCount=pixels.length;
    return new RgbdFramePair(d,rgb,null,null,n,0,0,1);
  }
  void liveWhileBlocked(ScannerModuleState s,int w,int h,RawRgbFrame rgb)throws Exception{
    PointCloud before=s.displayedCloud();
    long drops=s.reconstructionQueueOverflows;
    synchronized(s.reconstructionStateLock){
      for(int n=1;n<=3;n++){
        short[] surface=new short[w*h];
        Arrays.fill(surface,(short)(1100+100*n));
        var sample=pair((int)(s.source.pairSequence+1),w,h,surface,rgb);
        synchronized(s.source.frameLock){s.source.pairSequence++;s.source.latestRgbdPair=sample;}
        s.liveView.nextMs=0;s.lastScanQueueMs=0;
        consumeKinectFrames();
        long end=captureClock()+2000;
        while(s.displayedCloud()==before&&captureClock()<end)Thread.sleep(2);
        var live=s.displayedCloud();
        check(live!=null&&live!=before&&live.size()>0,"preview stalled during ICP "+s.liveView.mailbox.lastError);
        check(Math.abs(live.points.get(0).z-(1.1f+.1f*n))<.002f,"stale cloud coordinates");
        check(live.size()<=s.config.previewPointDisplayMaxPoints,"live cloud budget");
        before=live;
      }
      check(s.reconstructionQueueOverflows>drops,"drop oldest");
      check(s.capturedKeyframes==0,"raw cloud should not be archived");
      dispatchUiAction(s.ui.ACTION_START);
      check(s.phase()==ScannerPhase.PAUSED&&s.displayedCloud()==s.uiPreviewCloud,"paused view");
    }
    idle(s);
    dispatchUiAction(s.ui.ACTION_RESET);idle(s);
    check(s.phase()==ScannerPhase.IDLE&&s.liveView.cloud==null,"stale view after reset");
  }
  void exercise()throws Exception{
    for(String id:List.of("1414","1473","1517","v2"))runProfile(id);
  }
  void runProfile(String id)throws Exception{
    studio=new StudioController(new StudioServices());
    var mod=new ScannerStudioModule(studio);
    studio.modules=new StudioModuleBase[]{mod};
    studio.activeModule=studio.ownedModule=0;studio.transitioning=false;
    boolean one=id.equals("v2");
    int w=one?512:640,h=one?424:480,cw=one?1920:w,ch=one?1080:h;
    var dev=new KinectDevice("test",one?"xbox-one":"xbox-360",id,"mock","Ready","","mock","","","","","depth,color",cw,ch,w,h,w,h,30,30);
    studio.services.devices.devices.add(dev);studio.services.devices.selectedKey=dev.registryKey();
    setupScannerModule();
    var s=mod.state;
    if(one){
      s.calibration.applyNativeIntrinsics(w,h,365,365,w*.5,h*.5);
      s.calibration.applyNativeColorIntrinsics(1080,1080,cw*.5f,ch*.5f,0,0);
    }
    short[] pixels=new short[w*h];
    for(int y=0;y<h;y++)for(int x=0;x<w;x++){
      double a=Math.pow((x-w*.5)/(w*.18),2)+Math.pow((y-h*.5)/(h*.25),2);
      pixels[y*w+x]=(short)(a<=1?1100-150*Math.sqrt(1-a):2300);
    }
    var rgb=new RawRgbFrame(new byte[cw*ch*3/2],cw,ch,studio.services.scannerProtocol.PIXEL_NV12,1,1000,.9f);
    for(int mode:new int[]{s.MODE_FUSION,s.MODE_TURNTABLE}){
      s.scanMode=mode;
      s.latestPair=pair(1,w,h,pixels,rgb);
      s.latestDepth=s.latestPair.depth;
      s.latestDepthDiagnostics=null; // preview diagnostics can lag acquisition
      s.uiPreviewCloud=new PointCloud();
      synchronized(s.reconstructionQueueLock){
        dispatchUiAction(s.ui.ACTION_START);
        check(s.scanActive&&scannerActionAllowed(s.ui.ACTION_START)&&scannerActionAllowed(s.ui.ACTION_RESET),"controls during start");
        dispatchUiAction(s.ui.ACTION_START);
        check(s.scanPaused,"early pause");
      }
      idle(s);
      check(s.uiPreviewCloud!=null,"preserve preview");
      dispatchUiAction(s.ui.ACTION_START);
      check(!s.scanPaused,"resume");
      check(s.phase()==ScannerPhase.SCANNING,"scanning state");
      liveWhileBlocked(s,w,h,rgb);
      s.latestPair=pair(1,w,h,pixels,rgb);s.latestDepth=s.latestPair.depth;
      dispatchUiAction(s.ui.ACTION_START);idle(s);
      for(int n=2;n<=10;n++){
        if(n==6&&id.equals("1414"))inject=true;
        var sample=pair(n,w,h,n==5?new short[w*h]:pixels,rgb);
        if(n==5)sample.depth.validCount=sample.depth.plausibleCount=0;
        check(queueScanFrame(sample),"frame submission");
        idle(s);
      }
      check(s.scanFrameErrors==(id.equals("1414")?1:0),"unexpected reconstruction exception "+s.status);
      check(s.scanActive&&!s.scanPaused&&s.capturedKeyframes>0&&s.reconstructionThread.isAlive(),"capture stalled "+s.status);
      System.out.println("PASS "+id+" "+scannerModeKey()+" frames="+s.scanInputFrames+" keyframes="+s.capturedKeyframes);
      dispatchUiAction(s.ui.ACTION_RESET);idle(s);
      check(!s.scanActive&&s.capturedKeyframes==0,"reset");
    }
    stopReconstructionWorker();
    s.rgbRegistration.setColorGeometry(cw,ch);
    var index=new DepthProjectionIndex();
    index.reset(cw,ch,121);
    for(int i=0;i<121;i++)index.insert(i,i%11+95,i/11+95,i==60?4000:1600);
    check(index.mm[index.supported(100,100,9,0,0)]==1600,"isolated background");
    var tracker=new SynSkeletonOnnxTracker(new SkeletonConfig(),s.calibration,s.rgbRegistration,s.source);
    try{
      check(tracker.rgbHandSession!=null,tracker.rgbHandStatus);
      float[][] seated=new float[58][4];
      seated[0]=new float[]{.5f,.22f,1500,.92f};
      seated[4]=new float[]{.4f,.38f,1500,.92f};
      seated[5]=new float[]{.6f,.38f,1500,.92f};
      seated[6]=new float[]{.32f,.5f,1500,.92f};
      seated[8]=new float[]{.25f,.45f,1500,.92f};
      var pose=tracker.buildPose(seated,s.latestDepth,900);
      check(pose.tracked&&!pose.leftAnkle.tracked()&&!pose.leftHip.tracked(),"seated pose");
      float[][] upper=new float[58][4];
      upper[4]=new float[]{.4f,.38f,1500,.16f};
      upper[5]=new float[]{.6f,.38f,1500,.16f};
      upper[0]=new float[]{.5f,.22f,1500,.16f};
      var partial=tracker.buildPose(upper,s.latestDepth,950);
      check(partial.tracked&&partial.trackingId==pose.trackingId,"partial torso");
      upper[0]=new float[4];
      check(tracker.buildPose(upper,s.latestDepth,1120).tracked,"brief occlusion of head");
      check(!tracker.buildPose(new float[58][4],s.latestDepth,1150).tracked,"no phantom body");
      check(tracker.buildPose(seated,s.latestDepth,1200).trackingId==pose.trackingId,"brief recovery");
      check(!tracker.buildPose(upper,s.latestDepth,1900).tracked,"expire shoulders-only");
      check(tracker.buildPose(seated,s.latestDepth,2000).trackingId!=pose.trackingId,"new identity after loss");
      var reference=new BodyReference();
      var viewport=new BodySkeletonPreview();
      PointCloud steady=new PointCloud();
      for(int y=-6;y<=6;y++)for(int x=-6;x<=6;x++)steady.add(new PVector(x*.01f,.16f+y*.01f,1.5f),0);
      for(int i=0;i<12;i++)steady.add(new PVector(0,.16f,1.15f),0);
      float scale=0;
      for(int i=0;i<60;i++){
        var subject=new SkeletonPose3D();
        subject.trackingId=9;subject.tracked=true;
        float z=i%2==0?1.36f:1.64f;
        subject.leftShoulder.set(new PVector(),new PVector(.18f,0,z),1,2);
        subject.rightShoulder.set(new PVector(),new PVector(-.18f,0,z),1,2);
        if(i%2==0){
          subject.leftWrist.set(new PVector(),new PVector(1.2f,-.7f,1.1f),1,2);
          subject.rightWrist.set(new PVector(),new PVector(-1.2f,.8f,1.9f),1,2);
        }
        reference.update(subject,steady,3000+i*33,tracker.cfg);
        var view=viewport.prepareFrame(subject,steady,0,0,450,600);
        if(i==0)scale=view.scale;
        check(view.valid&&view.scale==scale&&view.cx==225,"varying zoom");
        check(Math.abs(subject.meanDepthM-1.5f)<.001f&&view.origin.z==subject.meanDepthM,"unstable Z");
      }
      pose.trackingId=9;
      pose.leftShoulder.world.set(.18f,0,1.5f);pose.rightShoulder.world.set(-.18f,0,1.5f);
      for(PVector point:steady.points)point.z=1.8f;
      for(int n=0;n<25;n++)reference.update(pose,steady,5200+n*33,tracker.cfg);
      check(Math.abs(pose.meanDepthM-1.8f)<.025f,"real depth change");
      System.out.println("PASS "+id+" stable zoom, chest depth, partial torso and reacquisition");
      var published=new BodyProcessedFrame();published.arrivalMs=500;
      check(published.fresh(540,80)&&!published.fresh(581,80)&&!published.fresh(499,80),"presentation age");
      short[] plane=new short[w*h];Arrays.fill(plane,(short)1500);
      var depth=pair(11,w,h,plane,rgb).depth;
      tracker.projected.build(depth,rgb,tracker.cal);
      var empty=new SkeletonPose3D();
      var center=tracker.cal.deproject(w/2,h/2,1500);
      var uv=tracker.cal.projectWorldRgb(center);
      empty.leftWrist.set(uv,center,.95f,2,"test",901);
      empty.rightWrist.set(uv,center,.95f,2,"test",901);
      tracker.rgbBuffer=new int[cw*ch];
      tracker.startHands();
      tracker.inferRgbHands(empty,depth,rgb,901);
      long deadline=captureClock()+4000;
      while(tracker.handResult==null&&captureClock()<deadline)Thread.sleep(2);
      var result=tracker.handResult;
      check(result!=null&&result.crops.length==2,"hand worker completion "+tracker.rgbHandStatus);
      check(result.usable(0,902,result.started+1,rgb)&&!result.usable(1,902,result.started+1,rgb)
         &&!result.usable(0,902,result.started+1000,rgb),"hand time and identity");
      tracker.decodeHand(result.crops[0],result.xx[0],result.yy[0],depth,rgb,901);
      tracker.decodeHand(result.crops[1],result.xx[1],result.yy[1],depth,rgb,901);
      check(tracker.handCalls==1&&!empty.leftHandDetail.handTracked()&&!empty.rightHandDetail.handTracked(),"blank batch "+tracker.rgbHandStatus);
      float[][] xx=new float[21][512],yy=new float[21][512];
      for(int i=0;i<21;i++){
        xx[i][192+(i%5)*32]=.82f;yy[i][310-i*6]=.92f;
      }
      var crop=tracker.new HandCrop(empty.leftHandDetail,empty.leftWrist,empty.leftElbow,rgb);
      tracker.decodeHand(crop,xx,yy,depth,rgb,903);
      check(empty.leftHandDetail.handTracked()&&empty.leftHandDetail.fingerCount==5,"SimCC to metric hand");
      float[][] sparseX=new float[21][512],sparseY=new float[21][512];
      for(int k=5;k<=8;k++){sparseX[k][220+8*k]=.16f;sparseY[k][420-28*k]=.18f;}
      var partialHand=new SkeletonHand3D("right");
      var right=tracker.new HandCrop(partialHand,empty.rightWrist,empty.rightElbow,rgb);
      tracker.decodeHand(right,sparseX,sparseY,depth,rgb,904);
      check(partialHand.handTracked()&&partialHand.fingerCount==1,"partial low-confidence hand");
      for(int k=0;k<21;k++){
        sparseX[k]=new float[512];sparseY[k]=new float[512];
        sparseX[k][256]=.95f;sparseY[k][256]=.95f;
      }
      var collapsed=new SkeletonHand3D("right");
      tracker.decodeHand(tracker.new HandCrop(collapsed,empty.rightWrist,empty.rightElbow,rgb),sparseX,sparseY,depth,rgb,905);
      check(!collapsed.handTracked(),"collapsed peaks");
      System.out.println("PASS "+id+" partial hand, blank input and collapsed peaks");
      var worker=tracker.handWorker;
      tracker.stopHands();
      check(!worker.worker.isAlive()&&tracker.handResult==null,"hand teardown");
      for(int repeat=0;repeat<5;repeat++){
        tracker.startHands();
        worker=tracker.handWorker;
        tracker.stopHands();
        check(!worker.worker.isAlive(),"worker leak");
      }
      var arm=new SkeletonJoint3D("left_elbow");var wrist=new SkeletonJoint3D("left_wrist");
      var old=new SkeletonJoint3D("left_wrist");
      arm.set(new PVector(),new PVector(0,0,1.5f),1,2,"test",1000);
      old.set(new PVector(),new PVector(.25f,0,1.5f),1,2,"test",1000);
      wrist.set(new PVector(),new PVector(.25f,0,4),1,2,"test",1040);
      tracker.stabilizeSegment(arm,wrist,old,1040,.50f);
      check(wrist.state==SkeletonJoint3D.PREDICTED&&wrist.world.z==1.5f,"brief occlusion");
      var lost=new SkeletonJoint3D("left_wrist");
      tracker.stabilizeSegment(arm,lost,wrist,1500,.50f);
      check(!lost.tracked(),"occlusion expires");
      check(!tracker.handPeakValid(0,511,512,512,.99f)&&tracker.handPeakValid(256,256,512,512,.9f),"hand border");
      float near=tracker.handCropPixels(old,rgb);old.world.z=3;
      check(near>tracker.handCropPixels(old,rgb),"hand crop scales with depth");
      check(tracker.sourcePixel(.5f,ch,cw)==ch*.5f,"letterbox inversion");
      var hand=new SkeletonHand3D("left");
      old.world.z=1.5f;
      for(int i=0;i<21;i++)hand.landmarks[i].set(new PVector(),new PVector(.25f+i*.003f,0,1.5f),.9f,2,"test",1000);
      hand.updateConfidence();
      check(tracker.handAnchored(hand,old)&&hand.fingerCount==5,"observed hand landmarks");
      System.out.println("PASS "+id+" depth, limbs, hand crop and landmarks");
    }finally{tracker.close();}
  }
}

