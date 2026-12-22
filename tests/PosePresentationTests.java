import processing.core.PVector;

public class PosePresentationTests extends SynKinectStudio {
  public static void main(String[] args) {
    try { new PosePresentationTests().runCases(); }
    catch(Throwable e){e.printStackTrace();System.exit(1);}
    System.exit(0);
  }
  void check(boolean condition,String message){
    if(!condition)throw new AssertionError(message);
  }
  void runCases() throws Exception {
    studio=new StudioController(new StudioServices());
    var interaction=new InteractivityStudioModule(studio);
    var mocap=new MocapStudioModule(studio);
    studio.modules=new StudioModuleBase[]{interaction,mocap};
    studio.activeModule=studio.ownedModule=0;
    studio.transitioning=false;
    var session=studio.services.processingBlocks.openBodyTracking(new InteractionI18n("en-US"),null,new BodyTrackingOptions());
    try {
      interaction.state.tracking=mocap.state.tracking=session;
      var preview=new BodySkeletonPreview();
      int failures=0;
      for(int module=0;module<2;module++){
        studio.activeModule=studio.ownedModule=module;
        for(int age:new int[]{40,180,350}){
          long now=millis64();
          var pose=new SkeletonPose3D();
          pose.tracked=true;pose.trackingId=1;
          pose.leftShoulder.set(new PVector(),new PVector(-.2f,0,1.5f),.9f,2);
          pose.rightShoulder.set(new PVector(),new PVector(.2f,0,1.5f),.9f,2);
          var frame=new BodyProcessedFrame();
          frame.publishedMs=now;
          frame.frameNumber=1;frame.skeleton=pose;frame.arrivalMs=now-age;
          frame.color=new BodyPreview(new int[]{0xff553322},1,1,false);
          session.processor.published=frame;
          session.runtime.preview.publish(new BodyPreview(new int[]{0xff123456},1,1,false));
          if(module==0)serviceInteractivityFrames();else serviceMocapFrames();
          var image=module==0?interaction.state.depthImage:mocap.state.depthImage;
          check(image.pixels[0]==(age>120?0xff123456:0xff553322),"RGB selection");
          check(!frame.presentable(now+351,1800,350),"pose expiration");
          check(!frame.presentable(now+1801,1800,3000),"sensor timeout");
          check(!frame.presentable(now-1,1800,350),"clock ordering");
          var displayed=module==0?interaction.state.skeleton:mocap.state.skeleton;
          boolean visible=displayed==pose&&preview.prepareFrame(displayed,null,0,0,640,480).valid;
          System.out.println((visible?"PASS ":"FAIL ")+(module==0?"interaction":"mocap")+" age_ms="+age);
          if(!visible)failures++;
        }
      }
      var last=session.processor.latest();
      last.publishedMs=last.arrivalMs=millis64()-session.skeleton.cfg.poseHoldMs-1;
      serviceMocapFrames();
      check(mocap.state.skeleton==null,"no stale body");
      session.clearPublished();
      check(session.latest()==null,"selection reset");
      check(failures==0,"valid poses hidden="+failures);
    }finally{session.close();}
  }
}
