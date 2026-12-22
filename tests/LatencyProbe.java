import java.util.*;
class LatencyProbe extends ScanPoseTests {
  public static void main(String[] args){
    try{new LatencyProbe().exercise();}catch(Throwable t){t.printStackTrace();System.exit(1);}
    System.exit(0);
  }
  @Override void exercise() throws Exception {
    studio=new StudioController(new StudioServices());
    var mod=new ScannerStudioModule(studio);
    studio.modules=new StudioModuleBase[]{mod};
    studio.activeModule=studio.ownedModule=0;studio.transitioning=false;
    var dev=new KinectDevice("test","xbox-360","1414","mock","Ready","","mock","","","","","depth,color",640,480,640,480,640,480,30,30);
    studio.services.devices.devices.add(dev);studio.services.devices.selectedKey=dev.registryKey();
    setupScannerModule();
    var s=mod.state;
    var cfg=new SkeletonConfig();
    cfg.load(studio.services.paths.resource("skeleton","config.properties"));
    var session=new SkeletonProcessingSession(cfg,s.calibration,s.rgbRegistration,s.source);
    var tracker=session.model;
    var rgb=new RawRgbFrame(new byte[640*480*3/2],640,480,studio.services.scannerProtocol.PIXEL_NV12,1,1000,.9f);
    short[] plane=new short[640*480];Arrays.fill(plane,(short)1500);
    var depth=pair(1,640,480,plane,rgb).depth;
    float[][] seated=new float[58][4];
    for(int j:new int[]{0,4,5,6,7,8,9,10,11})seated[j]=new float[]{.4f+.2f*(j%2),.2f+.05f*j,1500,.95f};
    tracker.startHands();
    double[][] samples=new double[5][20];
    for(int n=-5;n<20;n++){
      long start=System.nanoTime();
      tracker.inferRgb(rgb,depth);
      long b=System.nanoTime();
      // Exercise the projection even if blank RGB did not trigger it in MoveNet.
      tracker.projected.build(depth,rgb,tracker.cal);
      var pose=tracker.buildPose(seated,depth,1000+n*33);
      long c=System.nanoTime();
      tracker.inferRgbHands(pose,depth,rgb,1000+n*33);
      long d=System.nanoTime();
      session.bodyCloud(depth,pose);
      long e=System.nanoTime();
      if(n>=0){samples[0][n]=(b-start)/1e6;samples[1][n]=(c-b)/1e6;samples[2][n]=(d-c)/1e6;samples[3][n]=(e-d)/1e6;samples[4][n]=(e-start)/1e6;}
    }
    int stage=0;
    String[] labels={"MoveNet","Projection and pose","Hand submission and fusion","Body cloud","Body path total"};
    for(double[] a:samples){
      Arrays.sort(a);
      System.out.printf(Locale.ROOT,"%s median_ms=%.2f p95_ms=%.2f%n",labels[stage++],(a[9]+a[10])/2,a[18]);
    }
    System.out.println("hand_last_ms="+tracker.handMs+" replaced="+tracker.handWorker.dropped);
    check(tracker.handCalls>0&&tracker.handResult!=null,"no completed hand batch");
    System.out.println("calls="+tracker.handCalls+" status="+tracker.rgbHandStatus);
    tracker.close();
  }
}
