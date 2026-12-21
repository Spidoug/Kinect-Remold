import processing.core.PVector;
import ai.onnxruntime.*;
import java.util.*;
import java.nio.*;
import java.nio.file.*;
import java.security.MessageDigest;

public class StudioTests extends SynKinectStudio {
  int failures;
  void check(boolean ok,String label){
    System.out.println((ok?"PASS ":"FAIL ")+label);
    if(!ok) failures++;
  }
  public static class Probe implements org.synkinect.studio.api.SynKinectStudioModule {
    public String id(){return "test.probe";}
    public String name(){return "Probe";}
    public void setup(org.synkinect.studio.api.StudioModuleContext context){}
  }
  void testModulePaths() throws Exception {
    Properties original=System.getProperties();
    Path home=Files.createTempDirectory("Studio install ").toRealPath();
    Path modules=home.resolve("modules"), jar=modules.resolve("probe.jar");
    try {
      System.setProperties((Properties)original.clone());
      System.clearProperty("synkinect.app.home");
      System.clearProperty("synkinect.studio.modules");
      System.setProperty("jpackage.app-path",home.resolve("SynKinectStudio.exe").toString());
      check(studioModulesDirectory().toPath().equals(modules),"Windows modules path before first install");
      Files.createDirectory(modules);
      try(var out=new java.util.jar.JarOutputStream(Files.newOutputStream(jar))){
        out.putNextEntry(new java.util.jar.JarEntry("META-INF/services/org.synkinect.studio.api.SynKinectStudioModule"));
        out.write(Probe.class.getName().getBytes(java.nio.charset.StandardCharsets.UTF_8));
      }
      var plugins=loadExternalStudioModules(null,Set.of());
      try{
        check(plugins.size()==1 && plugins.get(0).key().equals("test.probe"),"installed module discovery");
      }finally{closeStudioModuleResources(plugins.toArray(new StudioModuleBase[0]));}
      System.setProperty("synkinect.app.home",home.resolve("Linux").toString());
      check(studioModulesDirectory().toPath().equals(home.resolve("Linux/modules")),"Linux module home");
      System.setProperty("synkinect.studio.modules","custom");
      check(studioModulesDirectory().toPath().equals(home.resolve("Linux/custom")),"relative module override");
      System.setProperty("synkinect.studio.modules",modules.toString());
      check(studioModulesDirectory().toPath().equals(modules),"absolute module override");
    }finally{
      System.setProperties(original);
      Files.deleteIfExists(jar);
      Files.deleteIfExists(modules);
      Files.deleteIfExists(home);
    }
  }
  void testCameraAndVideo() throws Exception {
    var cfg=new AppConfig();
    var view=new Scanner3DViewport();
    var center=new PVector(.15f,.03f,1.2f);
    var fit=view.cubeFit(center,.4f,center,-.42f,.22f);
    view.updateFraming(fit,800,600,cfg);
    float initial=view.frameFit.scale;
    view.updateFraming(view.cubeFit(center,.4004f,center,-.42f,.22f),800,600,cfg);
    check(initial==view.frameFit.scale,"preview and Scan share framing despite numeric guard");
    view.updateFraming(view.cubeFit(center,.8f,center,-.42f,.22f),800,600,cfg);
    check(Math.abs(view.frameFit.scale*2-initial)<.01,"automatic zoom out for larger detection");
    for(int i=0;i<100;i++)view.updateFraming(fit,800,600,cfg);
    check(view.frameFit.scale>initial*.8f,"delayed zoom in after stable smaller detection");
    view.updateFraming(fit,300,200,cfg);
    check(view.frameFit.scale*fit.spanX<=300 && view.frameFit.scale*fit.spanY<=200,"viewport resize fits rotated detection");
    var stream=new BodyPreviewStream();
    studio=new StudioController(new StudioServices());
    var source=new KinectSource(cfg,null,null);
    for(int i=0;i<30;i++){
      DepthFrame depth=new DepthFrame();depth.width=2;depth.height=1;depth.frameNumber=i;
      depth.depth=new short[]{(short)(500+100*i),0};
      stream.submit(new BodyVisionSnapshot(depth,null,null,100*i),null,15);
      source.latestDepthFrame=depth;
    }
    var latest=stream.poll();
    check(latest!=null&&latest.pixels[0]==stream.metricDepthPreview(source.latestDepthFrame)[0]&&stream.poll()==null,"live depth advances without skeleton solver");
    source.pairSequence=91;source.resetConnectionState(true);
    source.latestDepthFrame=new DepthFrame();source.latestDepthFrame.frameNumber=1;
    check(source.pairSequence==91&&source.latestDepthAfter(29)!=null,"stream counters survive reconnect");
    var config=new SurveillanceConfig();
    var queue=new SurveillanceSource(null,config);
    for(int i=0;i<80;i++){var frame=new SurveillanceFrame();frame.frameNumber=i;queue.enqueue(frame);}
    check(queue.poll().frameNumber==79&&queue.dropped==79&&queue.poll()==null,"surveillance skips stale backlog");
    queue.running=true;queue.connected=true;queue.lastFrameMs=100;
    var protocol=studio.services.surveillanceProtocol;
    byte[] header=new byte[SurveillanceProtocol.FRAME_HEADER_BYTES];
    ByteBuffer.wrap(header).order(ByteOrder.LITTLE_ENDIAN).putInt(protocol.FRAME_MAGIC).putInt(protocol.VERSION)
      .putInt(protocol.MODE_RGB).putInt(4).putInt(2).putInt(SurveillanceProtocol.PIXEL_NV12).putInt(12).putInt(0).putLong(31);
    LocalTransport input=new LocalTransport(){
      @Override void readFully(byte[] target){
        if(target.length==header.length)System.arraycopy(header,0,target,0,header.length);
        else Arrays.fill(target,(byte)128);
      }
    };
    queue.readFrame(input,queue.runGeneration,new byte[header.length]);
    check(queue.poll().frameNumber==31,"NV12 surveillance transport");
    queue.readFrame(input,queue.runGeneration-1,new byte[header.length]);
    check(queue.poll()==null,"ignore retired surveillance worker");
    queue.reconnectIfStalled(queue.lastFrameMs+studio.config.transportReadTimeoutMs+1);
    check(!queue.connected,"stalled surveillance stream reconnects");
    byte[] data=new byte[320*240*3/2];Arrays.fill(data,(byte)128);
    int retained=0,changes=0,lastColor=0;long last=0;
    for(int i=0;i<30;i++){
      long now=1000+i*1000/30;
      Arrays.fill(data,0,320*240,(byte)(40+i*5));
      var image=surveillanceRgbImage(data,320,240,config,now,"Test");
      int color=image.getRGB(10,10);
      if(color!=lastColor)changes++;
      lastColor=color;
      if(retentionDue(now,last,5)){
        if(encodeRetentionJpeg(image,config).length>0)retained++;
        last=now;
      }
    }
    check(changes==30&&retained==5,"30 changing RGB previews with five JPEG recordings");
    check(surveillanceIrImage(new byte[320*240*2],320,240,config,1000,"IR")!=null,"infrared preview");
  }
  void testBuiltins(){
    var modules=new LinkedHashMap<String,StudioModuleBase>();
    for(var factory:builtinStudioPlugins()){
      var module=factory.create(studio);
      modules.put(module.key(),module);
      check(module.key().equals(factory.id())&&module.localState()!=null,"registered "+factory.id());
    }
    check(modules.size()==6,"six distinct built-in modules");
    var scanner=((ScannerStudioModule)modules.get("scanner")).state;
    scanner.boundingBox=new BoundingBoxTracker(new AppConfig());
    scanner.boundingBox.locked=true;scanner.uiPreviewCloud=new PointCloud();
    var motion=((MocapStudioModule)modules.get("mocap")).state;
    motion.cloud=new PointCloud();motion.fps=30;
    var interaction=((InteractivityStudioModule)modules.get("interactivity")).state;
    interaction.controlEnabled=true;
    var event=new org.synkinect.studio.api.StudioContextEvent(
      org.synkinect.studio.api.StudioContextEvent.DEVICES_CHANGED |
      org.synkinect.studio.api.StudioContextEvent.SELECTION_CHANGED,"en-US",1,null,List.of());
    for(var module:modules.values())module.contextChanged(event);
    check(scanner.uiPreviewCloud==null&&!scanner.boundingBox.locked,"clear scanner volume on sensor switch");
    check(motion.cloud==null&&motion.fps==0,"clear motion data on sensor switch");
    check(!interaction.controlEnabled,"release input control on sensor switch");
  }
  void testMedia() throws Exception {
    var frame=new SpatialAudioFrame();
    var dsp=new SpatialAudioEngine(new SpatialAudioConfig());
    check(dsp.process(frame).rms==0,"acoustic silence");
    frame.channelMask=15;
    for(int i=0;i<256;i++)for(int channel=0;channel<4;channel++)
      frame.samples[channel][i]=(int)(Math.sin(i*.39)*200000000);
    var scan=dsp.process(frame);
    check(scan.rms>0&&Float.isFinite(scan.azimuthDeg)&&Float.isFinite(scan.confidence),"acoustic four-channel signal");
    Path tmp=Files.createTempDirectory("studio media ");
    try{
      var recorder=new WavRecorder();
      Path wav=tmp.resolve("audio.wav");
      recorder.start(wav.toFile());
      frame.channelMask=7;
      recorder.accept(frame);recorder.stop();
      ByteBuffer audio=ByteBuffer.wrap(Files.readAllBytes(wav)).order(ByteOrder.LITTLE_ENDIAN);
      check(audio.getInt(4)==audio.capacity()-8&&audio.getInt(40)==4096&&audio.getShort(22)==4&&audio.getInt(24)==16000,"four-channel WAV header");
      check(audio.getInt(60)==frame.samples[0][1]&&audio.getInt(72)==0,"WAV interleaving and invalid microphone");
      Path avi=tmp.resolve("event.avi");
      var videoCfg=new SurveillanceConfig();
      byte[] jpeg=encodeRetentionJpeg(new java.awt.image.BufferedImage(320,240,java.awt.image.BufferedImage.TYPE_INT_RGB),videoCfg);
      try(var writer=new MjpegAviWriter(avi.toFile(),320,240,5)){
        writer.addJpeg(jpeg);writer.addJpeg(jpeg);
      }
      ByteBuffer video=ByteBuffer.wrap(Files.readAllBytes(avi)).order(ByteOrder.LITTLE_ENDIAN);
      check(video.getInt(4)==video.capacity()-8&&video.getInt(48)==2&&video.getInt(video.capacity()-36)==32,"AVI frame count and index");
      var filter=new InteractionOneEuro(1,.05f,1);
      filter.filter(0,100);float middle=filter.filter(1,116);
      check(middle>0&&middle<1&&filter.filter(.25f,800)==.25f,"interaction jitter filter and reacquisition");
      var bvh=new MocapBvhRecorder();
      int n=MOCAP_BONES.length;
      float[] position=new float[n*3],orientation=new float[n*4];
      for(int i=0;i<n;i++)orientation[i*4+3]=1;
      bvh.start(tmp.toFile(),null);
      for(int i=0;i<2;i++)bvh.add(new MocapPose(null,"test",100+40*i,0,i,1,true,false,1,
        position,orientation,position,orientation,new float[n],new boolean[n],MOCAP_DEFAULT_LENGTHS));
      String motion=Files.readString(bvh.stop().toPath());
      check(motion.startsWith("HIERARCHY")&&motion.contains("Frames: 2\nFrame Time: 0.040000")&&!motion.contains("NaN"),"BVH export and sample rate");
    }finally{
      try(var files=Files.list(tmp)){for(Path file:files.toList())Files.deleteIfExists(file);}
      Files.deleteIfExists(tmp);
    }
  }
  void testCalibration() throws Exception {
    Path temp=Files.createTempDirectory("studio-depth-");
    var store=new DepthCalibrationStore(){
      @Override java.io.File root(){return temp.toFile();}
      @Override String keyFor(String id){return "module:"+id;}
    };
    var p=new DepthCorrectionProfile("sensor",2,2);
    p.gridX=2; p.gridY=2; p.bins=2; p.w0=.5f; p.w1=1.5f;
    p.grid=new float[8]; p.calibrated=true;
    Path file=store.fileFor("module:sensor").toPath();
    try {
      store.save(p);
      var loaded=store.load("sensor",2,2);
      check(loaded!=null && loaded.correctMm(0,1000)==1000,"calibration round trip");
      check(store.load("sensor",1,2)==null,"reject mismatched dimensions");
      byte[] bytes=Files.readAllBytes(file);
      bytes[7]=2;
      Files.write(file,bytes);
      check(store.load("sensor",2,2)==null,"reject obsolete calibration format");
      p.bins=Integer.MAX_VALUE;
      store.save(p);
      check(store.load("sensor",2,2)==null,"reject oversized lookup table");
      p.bins=2; p.grid[0]=Float.NaN;
      store.save(p);
      check(store.load("sensor",2,2)==null,"reject invalid calibration values");
      check(store.delete("sensor") && !Files.exists(file),"delete calibration");
    } finally {
      Files.deleteIfExists(file);
      Files.deleteIfExists(temp);
    }
  }
  void runTests() throws Exception {
    testModulePaths();
    testCameraAndVideo();
    testBuiltins();
    testMedia();
    testCalibration();
    var cfg=new AppConfig();
    var pose=new RigidTransform();
    var scan=new ScanCoverageTracker(cfg);
    for(int sign:new int[]{1,-1}){
      scan.reset();
      for(int i=0;i<400;i++){scan.updateTracking(pose,null,sign);scan.confirmAcquisition();}
      check(scan.complete,"full rotation "+sign);
    }
    scan.reset();
    for(float delta:new float[]{Float.NaN,Float.POSITIVE_INFINITY,50,.001f})scan.updateTracking(pose,null,delta);
    check(scan.sweepDeg==0&&scan.direction==0,"reject noise");
    for(int i=0;i<1000;i++){
      scan.updateTracking(pose,null,i%20<10?1:-1);
      scan.confirmAcquisition();
    }
    check(!scan.complete&&scan.coverageFraction()<.1,"oscillation coverage "+scan.coverageFraction());
    scan.reset();
    for(int i=0;i<140;i++){
      scan.updateTracking(pose,null,i<110?1:-2);
      scan.confirmAcquisition();
    }
    check(scan.coverageFraction()<.36,"reverse coverage "+scan.coverageFraction());
    scan.reset();
    for(int i=0;i<80;i++)scan.updateTracking(pose,null,1);
    float before=scan.sweepDeg;
    for(int i=0;i<20;i++)scan.updateTracking(pose,null,i<10?-1:1);
    check(abs(scan.sweepDeg-before)<.01,"return to previous angle");
    var fit=new QuaternionFit();
    var random=new Random(42);
    float worst=0;
    for(int trial=0;trial<160;trial++){
      var src=new ArrayList<PVector>();var dst=new ArrayList<PVector>();
      float theta=trial*PI/80;
      for(int i=0;i<32;i++){
        var p=new PVector(random.nextFloat(),random.nextFloat(),random.nextFloat());
        src.add(p);dst.add(new PVector(cos(theta)*p.x-sin(theta)*p.y+1,sin(theta)*p.x+cos(theta)*p.y-2,p.z+3));
      }
      for(var transform:List.of(fit.fit(src,dst),fit.fitWeighted(src,dst,new ArrayList<>(Collections.nCopies(src.size(),1f)))))
        for(int i=0;i<src.size();i++)worst=max(worst,PVector.dist(transform.apply(src.get(i)),dst.get(i)));
    }
    check(worst<.0001,"320 rigid fits max error "+worst);
    var plane=new ArrayList<>(List.of(new PVector(),new PVector(1,0,0),new PVector(0,1,0),new PVector(0,0,1)));
    var target=new ArrayList<>(List.of(new PVector(1,2,3),new PVector(2,2,3),new PVector(1,1,3),new PVector(50,50,50)));
    var weights=new ArrayList<>(List.of(1f,2f,3f,0f));
    var halfTurn=fit.fitWeighted(plane,target,weights);
    check(PVector.dist(halfTurn.apply(plane.get(3)),new PVector(1,2,2))<1e-5,"planar half turn ignores outlier");
    weights.set(1,Float.NaN);
    check(fit.fitWeighted(plane,target,weights).apply(new PVector()).mag()==0,"too few weighted pairs");
    byte[] gray=new byte[64];Arrays.fill(gray,(byte)128);
    int[] pixels=new int[64];
    check(RgbHqProcessor.decodeBayerGrbg(gray,8,8,pixels)&&Arrays.stream(pixels).allMatch(c->c==0xff808080),"Bayer gray");
    check(!RgbHqProcessor.decodeBayerGrbg(gray,8,8,new int[63]),"short output");
    check(!RgbHqProcessor.decodeBayerGrbg(new byte[0],0,0,new int[0]),"empty image");
    check(!RgbHqProcessor.decodeBayerGrbg(new byte[0],65536,65536,new int[0]),"overflow");
    check(RgbHqProcessor.bayerGrbgToNv12(gray,8,8).length==96,"NV12");
    check(RgbHqProcessor.bayerGrbgToNv12(new byte[15],3,5)==null,"odd NV12");
    String home=System.getProperty("synkinect.app.home");
    if(home!=null){
      var props=new Properties();
      try(var stream=Files.newInputStream(Path.of("config/build.env"))){props.load(stream);}
      for(String name:List.of("movenet","rtmpose-hand")){
        var path=Path.of(home,"data","skeleton",name+".onnx");
        var hash=HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(Files.readAllBytes(path)));
        if(!hash.equals(props.getProperty("REMOLD_"+name.toUpperCase(Locale.ROOT).replace('-','_')+"_MODEL_SHA256")))throw new AssertionError(name);
      }
      var config=new SkeletonConfig();config.trackingMode="rgb";
      var tracker=new SynSkeletonOnnxTracker(config,null,null,null);
      try{
        check(tracker.session!=null,tracker.lastReason);
        check(tracker.rgbHandSession!=null,tracker.rgbHandStatus);
        var current=new SkeletonPose3D();
        var old=new SkeletonPose3D();
        current.head.state=old.head.state=SkeletonJoint3D.TRACKED;
        current.head.world.set(0.1f,0,1);
        old.head.world.set(0,0,1);
        tracker.smoothHands(current,old);
        check(current.head.world.x==0.1f,"hand pass leaves body untouched");
        tracker.previous=old;
        tracker.trackRgb(null,null,100);
        check(tracker.previous==null,"missing RGB-D clears filter history");
        tracker.rgbBuffer=new int[]{0xff123456};
        try(var input=tracker.rgbTensor(1,1);
            var result=tracker.session.run(Map.of(tracker.inputName,input))){
          check(((float[][][][])result.get(0).getValue())[0][0].length==17,"MoveNet inference");
        }
        try(var input=OnnxTensor.createTensor(tracker.env,FloatBuffer.allocate(256*256*3),new long[]{1,3,256,256});
            var result=tracker.rgbHandSession.run(Map.of(tracker.rgbHandInputName,input))){
          for(int i=0;i<2;i++)check(((float[][][])result.get(i).getValue())[0].length==21,"hand inference "+i);
        }
      }finally{tracker.close();}
    }else System.out.println("SKIP ONNX (set synkinect.app.home)");
    if(failures>0)throw new AssertionError(failures);
  }
  public static void main(String[] args){
    try{new StudioTests().runTests();}catch(Throwable error){error.printStackTrace();System.exit(1);}
  }
}
