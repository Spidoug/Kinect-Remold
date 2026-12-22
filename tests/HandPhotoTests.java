import java.awt.image.BufferedImage;
import java.util.Arrays;
import java.io.File;
import javax.imageio.ImageIO;
import processing.core.PVector;

// Public MediaPipe pointing_up.jpg. Wrist and metric plane supplied by the fixture.
// Tests the packaged RTMPose model, asynchronous result association and 3D decoding.
public class HandPhotoTests extends ScanPoseTests {
  public static void main(String[] args){
    try{new HandPhotoTests().exercisePhoto(ImageIO.read(new File(args[0])));}
    catch(Throwable e){e.printStackTrace();System.exit(1);}
    System.exit(0);
  }
  void exercisePhoto(BufferedImage image)throws Exception{
    int failures=0;
    for(boolean one:new boolean[]{false,true}){
      studio=new StudioController(new StudioServices());
      var mod=new ScannerStudioModule(studio);
      studio.modules=new StudioModuleBase[]{mod};
      studio.activeModule=studio.ownedModule=0;studio.transitioning=false;
      int w=one?512:640,h=one?424:480,cw=one?1920:w,ch=one?1080:h;
      var dev=new KinectDevice("test",one?"xbox-one":"xbox-360",one?"v2":"1414","mock","Ready","","mock","","","","","depth,color",cw,ch,w,h,w,h,30,30);
      studio.services.devices.devices.add(dev);studio.services.devices.selectedKey=dev.registryKey();
      setupScannerModule();
      var s=mod.state;
      if(one){
        s.calibration.applyNativeIntrinsics(w,h,365,365,w*.5,h*.5);
        s.calibration.applyNativeColorIntrinsics(1080,1080,cw*.5f,ch*.5f,0,0);
      }
      s.rgbRegistration.setColorGeometry(cw,ch);
      var cfg=new SkeletonConfig();
      cfg.load(studio.services.paths.resource("skeleton","config.properties"));
      var tracker=new SynSkeletonOnnxTracker(cfg,s.calibration,s.rgbRegistration,s.source);
      try{
        for(int mm:new int[]{1200,2000,3000}){
          tracker.reset();tracker.startHands();
          var rgb=new RawRgbFrame(new byte[cw*ch*3/2],cw,ch,studio.services.scannerProtocol.PIXEL_NV12,1,1000,.9f);
          short[] plane=new short[w*h];Arrays.fill(plane,(short)mm);
          var depth=pair(1,w,h,plane,rgb).depth;
          tracker.projected.build(depth,rgb,tracker.cal);
          PVector center=tracker.cal.deproject(w/2,h/2,mm);
          PVector uv=tracker.cal.projectWorldRgb(center);
          float scale=s.rgbRegistration.colorFocalPixels()/mm;
          tracker.rgbBuffer=new int[cw*ch];
          Arrays.fill(tracker.rgbBuffer,0xff999999);
          for(int y=0;y<ch;y++)for(int x=0;x<cw;x++){
            int sx=Math.round(170+(x-uv.x)*1.15f/scale),sy=Math.round(284+(y-uv.y)*1.15f/scale);
            if(sx>=0&&sy>=0&&sx<image.getWidth()&&sy<image.getHeight())tracker.rgbBuffer[y*cw+x]=image.getRGB(sx,sy);
          }
          var body=new SkeletonPose3D();body.trackingId=1;body.tracked=true;
          body.leftWrist.set(uv,center,.9f,2,"fixture",1000);
          body.leftElbow.set(new PVector(uv.x,uv.y+scale*230),new PVector(0,.23f,center.z),.95f,2,"fixture",1000);
          tracker.inferRgbHands(body,depth,rgb,1000);
          long deadline=captureClock()+4000;
          while(tracker.handResult==null&&captureClock()<deadline)Thread.sleep(2);
          check(tracker.handResult!=null,"hand worker "+tracker.rgbHandStatus);
          tracker.inferRgbHands(body,depth,rgb,1000+tracker.handMs);
          var hand=body.leftHandDetail;
          int observed=0;
          for(var point:hand.landmarks)if(point.tracked())observed++;
          boolean ok=hand.handTracked()&&hand.indexTip().tracked()&&hand.indexTip().world.y<center.y-.08f;
          if(!ok)failures++;
          System.out.println((ok?"PASS ":"FAIL ")+cw+"x"+ch+" depth_mm="+mm+" points="+observed+" index="+hand.indexTip().world+" hand_ms="+tracker.handMs);
          tracker.stopHands();
        }
      }finally{tracker.close();stopReconstructionWorker();}
    }
    check(failures==0,"missed cases="+failures);
  }
}
