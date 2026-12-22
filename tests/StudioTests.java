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
    java.nio.file.Path dataFixture=java.nio.file.Files.createTempDirectory("studio-folders");
    try{
      var installed=dataFixture.resolve("Desktop");
      java.nio.file.Files.createDirectories(installed);
      java.nio.file.Files.createFile(installed.resolve(".setup-files"));
      var runtime=installed.resolve("applications/SynKinectStudio").toFile();
      var portable=dataFixture.resolve("portable").toFile();
      if(System.getProperty("kinect.remold.userData","").isEmpty()){
        check(studioDataRoot(runtime).equals(dataFixture.resolve("UserData").resolve(System.getProperty("user.name")).toFile()),"installed recordings outside replaceable Desktop image");
        check(studioDataRoot(portable).equals(new java.io.File(portable,"UserData")),"portable data in application folder");
        check(studioLogDirectory().toPath().startsWith(studio.services.paths.userData.toPath()),"logs share output root");
      }
      java.nio.file.Files.delete(installed.resolve(".setup-files"));
      java.nio.file.Files.delete(installed);
    }finally{java.nio.file.Files.deleteIfExists(dataFixture);}
    var isolated=new RgbdSession(new InteractionI18n("en-US"));
    var onlyRgb=new RawRgbFrame(new byte[]{1,2,3,(byte)255},1,1,studio.services.scannerProtocol.PIXEL_BGRA32,1,1,1);
    isolated.source.offerRgb(onlyRgb);
    var early=new BodyPreviewStream();
    early.submit(new BodyVisionSnapshot(null,null,isolated.source.latestPreviewRgb,100),isolated,15);
    var firstColor=early.poll();
    check(firstColor!=null&&firstColor.pixels[0]==0xff030201&&isolated.source.latestRgbdPair==null,"RGB preview without a depth frame");
    check(firstColor.pixels==onlyRgb.trackingPixels(isolated.source),"preview and inference share the same RGB decode");
    check(early.acquire(1)!=firstColor.pixels,"cached RGB remains private to its frame");
    var cadence=new BodyPreviewStream();
    int shown=0;
    for(int n=0;n<90;n++){
      cadence.submit(new BodyVisionSnapshot(null,null,onlyRgb,Math.round(n*1000.0/30)),isolated,30);
      if(cadence.poll()!=null)shown++;
    }
    check(shown==90,"preview accepts 30 Hz timestamps without rounding drops");
    isolated.source.resetConnectionState(false);
    check(isolated.source.latestPreviewRgb==null,"reconnect clears unpaired preview");
    var fallback=isolated.source;
    fallback.configureFactoryDepthCalibration(false,0,0,0,0);
    check(!fallback.metricDepthCalibrated&&!fallback.factoryDepthCalibrationValid&&fallback.factoryDepthRawToMm[760]>950&&fallback.factoryDepthRawToMm[760]<1050,"uncalibrated disparity gives estimated depth");
    check(fallback.factoryDepthRawToMm[0]==0&&fallback.factoryDepthRawToMm[2047]==0&&fallback.factoryDepthRawToMm[1250]==0,"invalid disparities remain empty");
    fallback.depthConnected=true;
    check(fallback.depthNotice().contains("approximate"),"uncalibrated warning");
    fallback.configureFactoryDepthCalibration(true,200,7.5,120,.105);
    check(fallback.factoryDepthCalibrationValid&&fallback.depthNotice().isEmpty(),"factory calibration takes priority");
    var estimated=new DepthDiagnostics();estimated.calibrated=false;estimated.plausiblePixels=307200;estimated.plausibleRatio=1;
    check(estimated.healthy(cfg),"uncalibrated scan allowed");
    estimated.plausiblePixels=0;
    check(!estimated.healthy(cfg),"empty frame still rejected");
    var videoSource=new SurveillanceSource(null,new SurveillanceConfig());
    videoSource.running=true;
    for(int n=0;n<64;n++){
      var frame=new SurveillanceFrame();frame.frameNumber=n;frame.mode=studio.services.surveillanceProtocol.MODE_RGB;
      videoSource.publish(frame,videoSource.runGeneration);
    }
    check(videoSource.pending!=null&&videoSource.awaitFrame().frameNumber==63&&videoSource.dropped==63,"surveillance keeps only newest live frame");
    videoSource.infrared=true;
    var videoFrame=new SurveillanceFrame();videoFrame.mode=studio.services.surveillanceProtocol.MODE_RGB;
    videoSource.publish(videoFrame,videoSource.runGeneration);
    check(videoSource.pending==null,"IR switch rejects late RGB");
    videoFrame.mode=studio.services.surveillanceProtocol.MODE_IR;
    videoSource.publish(videoFrame,videoSource.runGeneration-1);
    check(videoSource.pending==null,"surveillance rejects old worker");
    videoSource.running=false;
    check(videoSource.awaitFrame()==null,"stopped surveillance returns without blocking");
    var index=new DepthProjectionIndex();
    index.reset(640,480,5000);
    var rand=new Random(502);
    for(int k=0;k<5000;k++)index.insert(k,rand.nextFloat()*660-10,rand.nextFloat()*500-10,500+rand.nextInt(3000));
    boolean match=true;
    for(int t=0;t<500;t++){
      float x=rand.nextFloat()*640,y=rand.nextFloat()*480,radius=t%2==0?18:36;
      int ref=t%2==0?1800:0,expected=-1;
      float best=radius*radius;
      for(int k=0;k<5000;k++){
        if(ref>0&&Math.abs(index.mm[k]-ref)>300)continue;
        float dx=x-index.u[k],dy=y-index.v[k],d=dx*dx+dy*dy;
        if(d<best||(d==best&&expected<0)){best=d;expected=k;}
      }
      match&=index.nearest(x,y,radius,ref,300)==expected;
    }
    check(match,"full-resolution body and wrist lookup matches exhaustive search");
    index.reset(32,32,3);
    index.insert(0,11,11,1000);index.insert(1,11,11,1800);
    check(index.nearest(11,11,1,0,0)==0&&index.nearest(11,11,1,1800,300)==1,"projection ties and depth gate");
    index.reset(32,32,3);
    check(index.nearest(11,11,10,0,0)==-1,"projection reset clears old cells");
    var pixels=new BodyPreviewStream();
    pixels.publish(new BodyPreview(new int[]{9},1,1));
    var held=pixels.poll();
    for(int n=0;n<10;n++){
      int[] buf=pixels.acquire(1);buf[0]=n+10;pixels.publish(new BodyPreview(buf,1,1));
    }
    check(held.pixels[0]==9&&pixels.poll().pixels[0]==19,"preview ownership while consumer holds previous image");
    var testDepth=new DepthFrame();testDepth.width=100;testDepth.height=100;testDepth.depth=new short[10000];
    for(int y=35;y<65;y++)for(int x=35;x<65;x++)testDepth.depth[y*100+x]=1000;
    var mask=new PointCloudBuilder(cfg,null).connectedTargetMask(testDepth,null,1,1,.1f);
    int kept=0;for(boolean active:mask)if(active)kept++;
    check(kept==900&&mask[5050],"full-resolution connected target");
    Arrays.fill(testDepth.depth,(short)0);
    var emptyMask=new PointCloudBuilder(cfg,null).connectedTargetMask(testDepth,null,2,1,.1f);
    boolean empty=true;for(boolean on:emptyMask)empty&=!on;
    check(empty&&emptyMask.length==2500&&mask[5050],"segmentation changes size without overwriting prior result");
    boolean colorMatch=MetricPreviewColors.rgb[0]==0xFF080B10;
    for(int mm=1;mm<65536;mm++){
      float t=constrain((mm-500)/4000f,0,1),lum=constrain(1.0f-.78f*t,.18f,1.0f);
      int color=0xFF000000|(round(88*lum)<<16)|(round(199*lum)<<8)|round(243*lum);
      colorMatch&=color==MetricPreviewColors.rgb[mm];
    }
    check(colorMatch,"all metric preview colors preserved");
    var direct=LiveProcessing.direct(null,32);direct.putInt(9);
    check(direct==LiveProcessing.direct(direct,32)&&direct.position()==0&&direct.order()==ByteOrder.nativeOrder(),"direct buffer reuse and byte order");
    var calTest=new Calibration();calTest.depthWidth=8;calTest.depthHeight=8;calTest.fx=calTest.fy=100;
    calTest.cx=4;calTest.cy=4;calTest.depthScale=.001f;calTest.valid=true;
    var gridCfg=new AppConfig();gridCfg.regR00=gridCfg.regR11=gridCfg.regR22=1;
    var gridCal=new SkeletonCalibration3D(calTest,new RgbDepthRegistration(gridCfg,calTest));
    var grid=new DepthFrame();grid.width=8;grid.height=8;grid.depth=new short[64];grid.depth[41]=1500;
    index.build(grid,new RawRgbFrame(new byte[0],8,8,0,1,1,1),gridCal);
    check(index.mm[41]==1500&&index.nearest(index.u[41],index.v[41],1,0,0)==41,"depth sample outside old stride retained");
    source.clearConsumerPairs();
    for(int i=1;i<=12;i++)source.latestRgbdPair=new RgbdFramePair(new DepthFrame(),null,null,null,++source.pairSequence,0,0,1);
    check(source.takeNewestPair().sequence==12&&source.takeNewestPair()==null&&source.droppedRgbdPairs==11,"scan skips stale pairs");
    check(Objects.equals(source.displayError(),source.depthWarning),"skipped preview pairs do not hide scanner status");
    check(source.latestRgbdPairAfter(11).sequence==12,"independent tracking cursor");
    source.latestRgbdPair=new RgbdFramePair(new DepthFrame(),null,null,null,++source.pairSequence,0,0,1);
    source.clearConsumerPairs();
    check(source.takeNewestPair()==null&&source.latestRgbdPairAfter(12).sequence==13,"consumer reset preserves independent readers");
    SpatialHash spatial=new SpatialHash(.04f,1);
    Random samples=new Random(713);
    PVector[] cloudPoints=new PVector[2000];
    for(int i=0;i<cloudPoints.length;i++){
      cloudPoints[i]=new PVector(samples.nextFloat()-0.5f,samples.nextFloat()-0.5f,samples.nextFloat()-0.5f);
      spatial.add(cloudPoints[i]);
    }
    boolean exact=true;
    for(int i=0;i<1000;i++){
      PVector query=new PVector(samples.nextFloat()-0.5f,samples.nextFloat()-0.5f,samples.nextFloat()-0.5f);
      float gate=.005f+samples.nextFloat()*.11f,limit=gate*gate;
      PVector expected=null;
      for(PVector candidate:cloudPoints){
        float x=query.x-candidate.x,y=query.y-candidate.y,z=query.z-candidate.z,d=x*x+y*y+z*z;
        if(d<limit){expected=candidate;limit=d;}
      }
      exact&=spatial.nearest(query,gate)==expected;
    }
    check(exact,"ICP nearest matches exhaustive search after resizing");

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
    var queue=new SurveillanceSource(null,config);queue.running=true;
    for(int i=0;i<80;i++){var frame=new SurveillanceFrame();frame.frameNumber=i;frame.mode=studio.services.surveillanceProtocol.MODE_RGB;queue.publish(frame,queue.runGeneration);}
    check(queue.pending!=null&&queue.awaitFrame().frameNumber==79&&queue.dropped==79&&queue.pending==null,"surveillance skips stale backlog");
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
    check(queue.pending!=null&&queue.awaitFrame().frameNumber==31,"NV12 surveillance transport");
    queue.readFrame(input,queue.runGeneration-1,new byte[header.length]);
    check(queue.pending==null,"ignore retired surveillance worker");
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
