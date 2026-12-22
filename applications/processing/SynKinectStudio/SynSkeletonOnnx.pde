// ===== SynSkeleton ONNX body-tracking backend =====
// RGB MoveNet and metric-depth SynSkeleton are selectable pose sources.
// Depth remains metric sensor evidence for the neural input and XYZ deprojection;
// no geometric/articulated pose solver is used as a fallback when the model is
// missing, fails, or does not observe a landmark.
class SynSkeletonOnnxTracker {
  static final int KP=58, BODY_KP=16, HAND_KP=21, IN_W=320, IN_H=240;
  final SkeletonConfig cfg;final SkeletonCalibration3D cal;final KinectSource rgbSource;
  OrtEnvironment env;OrtSession session;String inputName="";File modelFile;
  OrtSession rgbHandSession;String rgbHandInputName="";volatile String rgbHandStatus="hand_model_missing";
  boolean dynamicHands;
  volatile long handCalls,handDetections;
  static final int HAND_SIDE=256;
  final DepthProjectionIndex projected=new DepthProjectionIndex();
  ByteBuffer bodyInput,handInput,depthInput;
  boolean rgbaInput;
  int rgbInputSize=192;int[] rgbBuffer;
  SkeletonPose3D previous=null;String lastReason="model_not_loaded";long trackingId=0,nextTrackingId=1;
  PVector lastTorso;
  long lastBodyTick;
  volatile float inferenceMs=0;long lastFrame=-1;

  SynSkeletonOnnxTracker(SkeletonConfig c,Calibration calibration,RgbDepthRegistration registration,KinectSource source){cfg=c;cal=new SkeletonCalibration3D(calibration,registration);rgbSource=source;load();}
  void reset(){lastTorso=null;lastBodyTick=0;handGeneration++;handResult=null;previous=null;trackingId=0;lastFrame=-1;lastReason=session==null?"model_not_loaded":"searching";}
  void close(){stopHands();try{if(session!=null)session.close();}catch(Throwable ignored){}session=null;try{if(rgbHandSession!=null)rgbHandSession.close();}catch(Throwable ignored){}rgbHandSession=null;}
  String status(){return lastReason;}

  File resolveModel(){
    String override=System.getProperty("synkinect.synskeleton.model","").trim();
    if(override.length()>0){File f=new File(override);if(f.isFile())return f;}
    String selected=cfg.trackingMode.equals("rgb")?cfg.rgbModelPath:cfg.depthModelPath;
    File packaged=studioRuntimeFile(selected);if(packaged.isFile())return packaged;
    File sketch=sketchFile(selected);if(sketch!=null&&sketch.isFile())return sketch;
    return null;
  }
  void load(){
    close();modelFile=resolveModel();
    if(modelFile==null){lastReason="synskeleton_model_missing";return;}
    try{
      env=OrtEnvironment.getEnvironment();
      try(OrtSession.SessionOptions opt=new OrtSession.SessionOptions()){
        opt.setIntraOpNumThreads(LiveProcessing.inferenceThreads());
        opt.setOptimizationLevel(OrtSession.SessionOptions.OptLevel.ALL_OPT);
        session=env.createSession(modelFile.getAbsolutePath(),opt);
      }
      if(cfg.trackingMode.equals("rgb")){
        inputName=session.getInputNames().iterator().next();
        ai.onnxruntime.NodeInfo node=session.getInputInfo().get(inputName);
        if(!(node.getInfo() instanceof ai.onnxruntime.TensorInfo))throw new IllegalArgumentException("RGB input must be a tensor");
        long[] dims=((ai.onnxruntime.TensorInfo)node.getInfo()).getShape();
        if(dims.length!=4||(dims[0]!=1&&dims[0]!=-1)||dims[1]<1||dims[1]>1024||dims[2]!=dims[1])
          throw new IllegalArgumentException("Expected square NHWC input with batch size 1 or dynamic batch");
        ai.onnxruntime.OnnxJavaType type=((ai.onnxruntime.TensorInfo)node.getInfo()).type;
        rgbaInput=dims[3]==4&&type==ai.onnxruntime.OnnxJavaType.UINT8;
        if(!rgbaInput&&(dims[3]!=3||type!=ai.onnxruntime.OnnxJavaType.INT32))
          throw new IllegalArgumentException("Expected MoveNet UINT8 RGBA or INT32 RGB");
        ai.onnxruntime.NodeInfo rgbOutput=session.getOutputInfo().values().iterator().next();
        if(!(rgbOutput.getInfo() instanceof ai.onnxruntime.TensorInfo))throw new IllegalArgumentException("MoveNet output must be a tensor");
        ai.onnxruntime.TensorInfo rgbInfo=(ai.onnxruntime.TensorInfo)rgbOutput.getInfo();
        long[] rgbShape=rgbInfo.getShape();
        if(rgbInfo.type!=ai.onnxruntime.OnnxJavaType.FLOAT||rgbShape.length!=4||rgbShape[0]!=1||rgbShape[1]!=1||rgbShape[2]!=17||rgbShape[3]!=3)
          throw new IllegalArgumentException("Expected MoveNet output FLOAT [1,1,17,3]");
        rgbInputSize=(int)dims[1];
        loadRgbHands();
      }else{
      if(!session.getInputNames().contains("depth_metric"))throw new IllegalArgumentException("Expected ONNX input depth_metric");
      inputName="depth_metric";
      ai.onnxruntime.NodeInfo node=session.getInputInfo().get(inputName);
      if(!(node.getInfo() instanceof ai.onnxruntime.TensorInfo))throw new IllegalArgumentException("Input must be a tensor");
      long[] dims=((ai.onnxruntime.TensorInfo)node.getInfo()).getShape();
      if(dims.length!=4||(dims[0]!=1&&dims[0]!=-1)||dims[1]!=1||dims[2]!=IN_H||dims[3]!=IN_W)
        throw new IllegalArgumentException("Expected ONNX input [1,1,240,320]");
      if(!session.getOutputNames().contains("keypoints"))throw new IllegalArgumentException("Expected ONNX output keypoints");
      ai.onnxruntime.NodeInfo outputNode=session.getOutputInfo().get("keypoints");
      if(!(outputNode.getInfo() instanceof ai.onnxruntime.TensorInfo))throw new IllegalArgumentException("Keypoints output must be a tensor");
      long[] outputShape=((ai.onnxruntime.TensorInfo)outputNode.getInfo()).getShape();
      if(outputShape.length!=3||(outputShape[0]!=1&&outputShape[0]!=-1)||outputShape[1]!=KP||outputShape[2]!=4)
        throw new IllegalArgumentException("Expected ONNX keypoints output [1,58,4]");
      }
      lastReason="searching";
    }catch(Throwable e){lastReason="synskeleton_load_error: "+shortError(e);close();}
  }

  SkeletonPose3D track(DepthFrame depth,long tick){
    SkeletonPose3D empty=new SkeletonPose3D();empty.poseSource="SynSkeleton.onnx";
    if(session==null){if(modelFile==null)load();empty.reason=lastReason;return empty;}
    if(depth==null||depth.depth==null){empty.reason="no_depth";lastReason=empty.reason;return empty;}
    try{
      long t0=System.nanoTime();float[][] kp=infer(depth);inferenceMs=(System.nanoTime()-t0)/1_000_000.0f;
      if(kp==null){empty.reason="model_output_invalid";lastReason=empty.reason;return empty;}
      SkeletonPose3D pose=buildPose(kp,depth,tick);lastFrame=depth.frameNumber;
      if(pose.tracked){previous=pose;lastReason="tracked_synskeleton";}else{previous=null;lastReason=pose.reason;}
      return pose;
    }catch(Throwable e){previous=null;empty.reason="synskeleton_inference_error";lastReason=empty.reason+": "+shortError(e);return empty;}
  }

  // MoveNet supplies body landmarks only; finger landmarks require a separately validated hand model.
  SkeletonPose3D trackRgb(DepthFrame depth,RawRgbFrame rgb,long tick){
    SkeletonPose3D empty=new SkeletonPose3D();empty.poseSource="MoveNet.onnx";
    if(session==null){empty.reason=lastReason;return empty;}
    if(depth==null||depth.depth==null||rgb==null||rgb.data==null){previous=null;empty.reason="waiting_for_synchronized_rgbd";lastReason=empty.reason;return empty;}
    try{
      long started=System.nanoTime();
      float[][] points=inferRgb(rgb,depth);
      if(points==null){previous=null;empty.reason="invalid_rgb_model_output";lastReason=empty.reason;return empty;}
      SkeletonPose3D pose=buildPose(points,depth,tick);pose.poseSource="MoveNet.onnx";
      if(rgbHandSession!=null&&pose.tracked&&(pose.leftWrist.tracked()||pose.rightWrist.tracked())){
        inferRgbHands(pose,depth,rgb,tick);
        // buildPose already filtered the body. Only the newly inferred hands remain.
        if(previous!=null&&previous.trackingId==pose.trackingId)smoothHands(pose,previous);
        pose.leftHandDetail.updateConfidence();pose.rightHandDetail.updateConfidence();
        derivePalmBodyJoint(pose.leftHand,pose.leftHandDetail,pose.leftWrist,tick);
        derivePalmBodyJoint(pose.rightHand,pose.rightHandDetail,pose.rightWrist,tick);
        copyFromHand(pose.leftHandTip,pose.leftHandDetail,12,.94f,tick);copyFromHand(pose.rightHandTip,pose.rightHandDetail,12,.94f,tick);
        copyFromHand(pose.leftThumb,pose.leftHandDetail,4,.94f,tick);copyFromHand(pose.rightThumb,pose.rightHandDetail,4,.94f,tick);
        pose.interactionConfidence=constrain(.55f*pose.torsoConfidence+.45f*max(pose.leftHandDetail.confidence,pose.rightHandDetail.confidence),0,1);
        pose.confidence=meanConfidence(pose.canonicalJoints());
      }
      inferenceMs=(System.nanoTime()-started)/1_000_000f;
      previous=pose.tracked?pose:null;
      lastFrame=depth.frameNumber;
      lastReason=pose.tracked?"tracked_rgb_body":"acquiring_rgb_body";
      pose.reason=lastReason;return pose;
    }catch(Throwable e){previous=null;empty.reason="rgb_inference_error";lastReason=empty.reason+": "+shortError(e);return empty;}
  }


  // The RGB hand teacher uses the same RTMPose SimCC output contract as DepthAutoLearn.
  // All 3D hand landmarks still require calibrated, observed depth measurements.
  void loadRgbHands(){
    rgbHandStatus="hand_model_missing";
    if(!cfg.handsEnabled){rgbHandStatus="disabled";return;}
    File model=studioRuntimeFile(cfg.handModelPath);
    if(model==null||!model.isFile())model=sketchFile(cfg.handModelPath);
    if(model==null||!model.isFile())return;
    try{
      try(OrtSession.SessionOptions options=new OrtSession.SessionOptions()){
        options.setIntraOpNumThreads(max(1,LiveProcessing.inferenceThreads()-1));
        options.setOptimizationLevel(OrtSession.SessionOptions.OptLevel.ALL_OPT);
        rgbHandSession=env.createSession(model.getAbsolutePath(),options);
      }
      rgbHandInputName=rgbHandSession.getInputNames().iterator().next();
      ai.onnxruntime.NodeInfo node=rgbHandSession.getInputInfo().get(rgbHandInputName);
      if(!(node.getInfo() instanceof ai.onnxruntime.TensorInfo))throw new IllegalArgumentException("Hand input must be a tensor");
      ai.onnxruntime.TensorInfo info=(ai.onnxruntime.TensorInfo)node.getInfo();
      long[] shape=info.getShape();
      if(shape.length!=4||(shape[0]!=1&&shape[0]!=-1)||shape[1]!=3||shape[2]!=HAND_SIDE||shape[3]!=HAND_SIDE||info.type!=ai.onnxruntime.OnnxJavaType.FLOAT)
        throw new IllegalArgumentException("Expected RTMPose hand FLOAT [1,3,256,256]");
      dynamicHands=shape[0]==-1;
      if(!rgbHandSession.getOutputNames().containsAll(Arrays.asList("simcc_x","simcc_y")))
        throw new IllegalArgumentException("Expected simcc_x and simcc_y");
      for(ai.onnxruntime.NodeInfo output:rgbHandSession.getOutputInfo().values()){
        if(!(output.getInfo() instanceof ai.onnxruntime.TensorInfo tensor))
          throw new IllegalArgumentException("SimCC output must be a tensor");
        long[] dims=tensor.getShape();
        if(tensor.type!=ai.onnxruntime.OnnxJavaType.FLOAT||dims.length!=3||
           (dims[0]!=1&&dims[0]!=-1)||(dims[1]!=HAND_KP&&dims[1]!=-1)||dims[2]==0)
          throw new IllegalArgumentException("Expected SimCC FLOAT [1,21,bins]");
      }
      rgbHandStatus="ready";
    }catch(Throwable e){rgbHandStatus="hand_model_error: "+shortError(e);try{if(rgbHandSession!=null)rgbHandSession.close();}catch(Throwable ignored){}rgbHandSession=null;}
  }

  class HandCrop {
    final SkeletonHand3D hand;
    final SkeletonJoint3D wrist;
    final float x,y,side;
    HandCrop(SkeletonHand3D h,SkeletonJoint3D w,SkeletonJoint3D elbow,RawRgbFrame rgb){
      hand=h;wrist=w;side=handCropPixels(w,rgb);
      float dx=elbow.observed()?w.image.x-elbow.image.x:0;
      float dy=elbow.observed()?w.image.y-elbow.image.y:0;
      float offset=min(.28f,.22f*side/max(1,sqrt(dx*dx+dy*dy)));
      x=w.image.x-side*.5f+dx*offset;y=w.image.y-side*.5f+dy*offset;
    }
  }

  // Only the hand worker touches handInput. It never mutates a published pose
  // or reads the body worker's depth index. The owner resolves peaks against
  // the current metric depth after verifying identity, age and wrist motion.
  volatile long handGeneration;
  volatile HandJob handResult;
  volatile LatestMailbox<HandJob> handWorker;
  volatile long handMs;
  class HandJob {
    final long generation=handGeneration,started=captureClock(),id,tick;
    final RawRgbFrame rgb;
    final int[] pixels;
    final HandCrop[] crops;
    final float[][][] xx,yy;
    HandJob(long id,long tick,RawRgbFrame rgb,int[] pixels,HandCrop[] crops){
      this.id=id;this.tick=tick;this.rgb=rgb;this.pixels=pixels;this.crops=crops;
      xx=new float[crops.length][][];yy=new float[crops.length][][];
    }
    boolean usable(long currentId,long sensorMs,long now,RawRgbFrame frame){
      return generation==handGeneration&&currentId==id&&sensorMs>=tick&&sensorMs-tick<=cfg.handMaxAgeMs
        &&now>=started&&now-started<=cfg.handMaxAgeMs&&rgb.width==frame.width&&rgb.height==frame.height;
    }
  }
  void startHands(){
    if(handWorker!=null&&!handWorker.isOpen()){
      if(handWorker.worker.isAlive())throw new IllegalStateException("Hand inference still stopping");
      handWorker=null;
    }
    if(rgbHandSession!=null&&handWorker==null)handWorker=new LatestMailbox<>("RTMPose-Hands",this::solveHands);
  }
  void stopHands(){
    LatestMailbox<HandJob> worker=handWorker;
    handGeneration++;
    if(worker!=null){
      worker.close(cfg.handMaxAgeMs*4L);
      if(!worker.worker.isAlive())handWorker=null;
    }
    handResult=null;
  }
  void solveHands(HandJob job){
    if(job.generation!=handGeneration||captureClock()-job.started>cfg.handMaxAgeMs)return;
    try{
      long start=captureClock();
      int batch=dynamicHands?job.crops.length:1;
      for(int i=0;i<job.crops.length;i+=batch)runHands(job,i,batch);
      handMs=captureClock()-start;
      if(job.generation==handGeneration){handResult=job;rgbHandStatus="ready";}
    }catch(Exception e){
      String error="hand_inference_error: "+shortError(e);
      if(!error.equals(rgbHandStatus))println("event=hand_error detail="+error);
      rgbHandStatus=error;
    }
  }
  void inferRgbHands(SkeletonPose3D pose,DepthFrame depth,RawRgbFrame rgb,long tick){
    LatestMailbox<HandJob> worker=handWorker;
    if(worker==null||rgbBuffer==null||rgbBuffer.length<rgb.width*rgb.height)return;
    HandCrop[] crops=new HandCrop[2];
    int n=0;
    if(pose.leftWrist.tracked()&&pose.leftWrist.world.z>0)
      crops[n++]=new HandCrop(pose.leftHandDetail,pose.leftWrist,pose.leftElbow,rgb);
    if(pose.rightWrist.tracked()&&pose.rightWrist.world.z>0)
      crops[n++]=new HandCrop(pose.rightHandDetail,pose.rightWrist,pose.rightElbow,rgb);
    if(n==0)return;
    HandJob result=handResult;
    worker.offer(new HandJob(pose.trackingId,tick,rgb,rgbBuffer,Arrays.copyOf(crops,n)));
    if(result==null||!result.usable(pose.trackingId,tick,captureClock(),rgb))return;
    for(int j=0;j<n;j++){
      HandCrop current=crops[j];
      for(int i=0;i<result.crops.length;i++){
        HandCrop prior=result.crops[i];
        if(!current.hand.side.equals(prior.hand.side)||PVector.dist(current.wrist.world,prior.wrist.world)>cfg.handMaxMotionM)continue;
        decodeHand(current,result.xx[i],result.yy[i],depth,rgb,tick);
      }
    }
  }

  float handCropPixels(SkeletonJoint3D wrist,RawRgbFrame rgb){
    float side=cal.sharedRegistration.colorFocalPixels()*cfg.handCropM/wrist.world.z;
    return constrain(side,.05f*min(rgb.width,rgb.height),min(rgb.width,rgb.height));
  }

  // Pixel-centred bilinear resampling preserves small fingertips when the
  // source crop spans far fewer pixels than the neural input tensor.
  float channelAt(int a,int b,int c,int d,int shift,float wx,float wy){
    float top=lerp((a>>shift)&255,(b>>shift)&255,wx);
    float bottom=lerp((c>>shift)&255,(d>>shift)&255,wx);
    return lerp(top,bottom,wy);
  }
  void runHands(HandJob job,int first,int batch)throws Exception{
    RawRgbFrame rgb=job.rgb;
    HandCrop[] crops=job.crops;
    int plane=HAND_SIDE*HAND_SIDE;
    int bytes=Float.BYTES*3*plane*batch;
    if(handInput==null)handInput=LiveProcessing.direct(null,Float.BYTES*6*plane);
    handInput.clear().limit(bytes);
    FloatBuffer pixels=handInput.asFloatBuffer();
    for(int b=0;b<batch;b++){
      HandCrop crop=crops[first+b];
      float scale=crop.side/HAND_SIDE;
      for(int y=0;y<HAND_SIDE;y++){
        float v=constrain(crop.y+(y+.5f)*scale,0,rgb.height-1);
        int y0=(int)v,row=y0*rgb.width,next=min(y0+1,rgb.height-1)*rgb.width;
        float wy=v-y0;
        for(int x=0;x<HAND_SIDE;x++){
          float u=constrain(crop.x+(x+.5f)*scale,0,rgb.width-1);
          int x0=(int)u,x1=min(x0+1,rgb.width-1);
          float wx=u-x0;
          int p=job.pixels[row+x0],q=job.pixels[row+x1];
          int r=job.pixels[next+x0],s=job.pixels[next+x1];
          int i=b*3*plane+y*HAND_SIDE+x;
          pixels.put(i,(channelAt(p,q,r,s,16,wx,wy)-123.675f)/58.395f);
          pixels.put(i+plane,(channelAt(p,q,r,s,8,wx,wy)-116.28f)/57.12f);
          pixels.put(i+2*plane,(channelAt(p,q,r,s,0,wx,wy)-103.53f)/57.375f);
        }
      }
    }
    try(OnnxTensor input=OnnxTensor.createTensor(env,pixels,new long[]{batch,3,HAND_SIDE,HAND_SIDE});
        OrtSession.Result output=rgbHandSession.run(java.util.Collections.singletonMap(rgbHandInputName,input))){
      handCalls++;
      float[][][] xx=(float[][][])output.get("simcc_x").orElseThrow().getValue();
      float[][][] yy=(float[][][])output.get("simcc_y").orElseThrow().getValue();
      for(int b=0;b<batch;b++){job.xx[first+b]=xx[b];job.yy[first+b]=yy[b];}
    }
  }

  int peakIndex(float[] scores){
    int best=0;
    for(int i=1;i<scores.length;i++)if(scores[i]>scores[best])best=i;
    return best;
  }

  void decodeHand(HandCrop crop,float[][] xx,float[][] yy,DepthFrame depth,RawRgbFrame rgb,long tick){
    SkeletonHand3D hand=crop.hand;
    int wristMm=round(crop.wrist.world.z*1000),valid=0;
    for(int k=0;k<HAND_KP;k++){
      int ix=peakIndex(xx[k]),iy=peakIndex(yy[k]);
      float peak=min(xx[k][ix],yy[k][iy]);
      if(!handPeakValid(ix,iy,xx[k].length,yy[k].length,peak))continue;
      float px=crop.x+ix*crop.side/xx[k].length,py=crop.y+iy*crop.side/yy[k].length;
      if(px<0||px>=rgb.width||py<0||py>=rgb.height)continue;
      int i=projected.supported(px,py,max(3,crop.side*cfg.handSearchFraction),wristMm,cfg.handDepthToleranceMm);
      if(i<0)continue;
      PVector xyz=cal.deproject(i%depth.width,i/depth.width,projected.mm[i]);
      if(PVector.dist(xyz,crop.wrist.world)>cfg.handAnchorM)continue;
      hand.landmarks[k].set(new PVector(px,py),xyz,constrain(peak,0,1),SkeletonJoint3D.INFERRED,"rtmpose-rgb-hand",tick);
      valid++;
    }
    if(valid<cfg.handMinPoints||!handAnchored(hand,crop.wrist)){
      for(SkeletonJoint3D joint:hand.landmarks)clearJoint(joint);
      clearJoint(hand.palm);hand.updateConfidence();return;
    }
    SkeletonJoint3D[] anchors={hand.landmarks[0],hand.landmarks[5],hand.landmarks[9],hand.landmarks[13],hand.landmarks[17]};
    deriveAverage(hand.palm,anchors,.88f,"rtmpose-rgb-palm",tick);
    if(!hand.palm.tracked())deriveAverage(hand.palm,hand.landmarks,.75f,"rtmpose-partial-palm",tick);
    hand.source="RTMPose Hand ONNX";hand.updateConfidence();
    if(hand.handTracked())handDetections++;
  }

  boolean handPeakValid(int x,int y,int nx,int ny,float peak){
    return x>0&&y>0&&x<nx-1&&y<ny-1&&Float.isFinite(peak)&&peak>=cfg.handMinPeak;
  }
  boolean handAnchored(SkeletonHand3D hand,SkeletonJoint3D wrist){
    int anchors=0;
    for(int i:new int[]{0,5,9,13,17}){
      SkeletonJoint3D point=hand.landmarks[i];
      if(point.tracked()&&PVector.dist(point.world,wrist.world)<=cfg.handAnchorM)anchors++;
    }
    if(anchors==0)return false;
    // One visible metacarpal is enough when multiple independent points
    // have depth support. Reject peaks collapsing onto a single pixel.
    int supported=0;
    PVector first=null;
    float spread=0;
    for(SkeletonJoint3D point:hand.landmarks){
      if(!point.tracked()||PVector.dist(point.world,wrist.world)>cfg.handAnchorM)continue;
      if(first==null)first=point.world;
      spread=max(spread,PVector.dist(first,point.world));
      supported++;
    }
    return supported>=cfg.handMinPoints&&spread>=.012f;
  }

  // Fit the full image in the square body input and invert the same padding
  // on output. Stretching 16:9 into a square distorts limb proportions.
  float sourcePixel(float normalized,int dimension,int side){
    return normalized*side-(side-dimension)*.5f;
  }
  OnnxTensor rgbTensor(int width,int height)throws Exception{
    int count=rgbInputSize*rgbInputSize;
    bodyInput=LiveProcessing.direct(bodyInput,count*(rgbaInput?4:12));
    ByteBuffer rgba=rgbaInput?bodyInput:null;
    java.nio.IntBuffer values=rgbaInput?null:bodyInput.asIntBuffer();
    for(int y=0;y<rgbInputSize;y++)for(int x=0;x<rgbInputSize;x++){
      int side=max(width,height);
      int sx=floor(sourcePixel((x+.5f)/rgbInputSize,width,side));
      int sy=floor(sourcePixel((y+.5f)/rgbInputSize,height,side));
      int color=sx>=0&&sy>=0&&sx<width&&sy<height?rgbBuffer[sy*width+sx]:0;
      if(rgbaInput)rgba.put((byte)(color>>16)).put((byte)(color>>8)).put((byte)color).put((byte)255);
      else values.put((color>>16)&255).put((color>>8)&255).put(color&255);
    }
    if(rgbaInput)return OnnxTensor.createTensor(env,rgba.flip(),new long[]{1,rgbInputSize,rgbInputSize,4},ai.onnxruntime.OnnxJavaType.UINT8);
    return OnnxTensor.createTensor(env,values.flip(),new long[]{1,rgbInputSize,rgbInputSize,3});
  }

  float[][] inferRgb(RawRgbFrame rgb,DepthFrame depth)throws Exception{
    rgbBuffer=rgb.trackingPixels(rgbSource);
    if(rgbBuffer==null)return null;
    float[][] result=new float[KP][4];
    try(OnnxTensor tensor=rgbTensor(rgb.width,rgb.height)){
      java.util.HashMap<String,OnnxTensor> inputs=new java.util.HashMap<String,OnnxTensor>();inputs.put(inputName,tensor);
      try(OrtSession.Result output=session.run(inputs)){
        Object raw=output.get(0).getValue();
        if(!(raw instanceof float[][][][]))return null;
        float[][][][] landmarks=(float[][][][])raw;
        if(landmarks.length!=1||landmarks[0].length!=1||landmarks[0][0].length!=17)return null;
        int[] mapped={0,0,0,0,5,6,7,8,9,10,11,12,13,14,15,16};
        // All 3D points are taken from calibrated depth, never guessed from RGB pixels.
        RgbDepthRegistration registration=cal.sharedRegistration;
        registration.setColorGeometry(rgb.width,rgb.height);
        int side=max(rgb.width,rgb.height);
        int[] parents={-1,-1,-1,-1,-1,-1,4,5,6,7,-1,-1,10,11,12,13};
        int torsoMm=0;
        boolean indexed=false;
        for(int j:new int[]{4,5,10,11,0,6,7,8,9,12,13,14,15}){
          int k=mapped[j];
          float[] point=landmarks[0][0][k];
          if(point==null||point.length<3||!Float.isFinite(point[0])||!Float.isFinite(point[1])||!Float.isFinite(point[2]))continue;
          float confidence=constrain(point[2],0,1);
          float threshold=(j==8||j==9)?cfg.wristMinConfidence:cfg.bodyMinConfidence;
          if(confidence<threshold)continue;
          if(!indexed){projected.build(depth,rgb,cal);indexed=true;}
          float px=sourcePixel(point[1],rgb.width,side),py=sourcePixel(point[0],rgb.height,side);
          if(px<0||px>=rgb.width||py<0||py>=rgb.height)continue;
          int ref=parents[j]<0?0:round(result[parents[j]][2]);
          if(torsoMm==0){
            float[] left=landmarks[0][0][5],right=landmarks[0][0][6];
            if(left[2]>=cfg.bodyMinConfidence&&right[2]>=cfg.bodyMinConfidence){
              float tx=sourcePixel((left[1]+right[1])*.5f,rgb.width,side);
              float ty=sourcePixel((left[0]+right[0])*.5f,rgb.height,side);
              int anchor=projected.supported(tx,ty,side*.021f,0,0);
              if(anchor>=0)torsoMm=projected.mm[anchor];
            }
          }
          int tolerance=ref>0?(j>=12?650:480):850;
          // Preserve the foreground on thin wrists, where a wide median includes the wall.
          boolean wrist=j==8||j==9;
          float radius=wrist&&ref>0?side*.018f:side*.036f;
          int bestIndex=projected.supported(px,py,radius,ref>0?ref:torsoMm,tolerance);
          if(bestIndex<0)continue;
          int bestMm=projected.mm[bestIndex];
          int dx=bestIndex%depth.width,dy=bestIndex/depth.width;
          result[j][0]=(dx+.5f)/depth.width;result[j][1]=(dy+.5f)/depth.height;
          result[j][2]=bestMm;result[j][3]=confidence;
        }
      }
    }
    return result;
  }

  float[][] infer(DepthFrame d)throws Exception{
    depthInput=LiveProcessing.direct(depthInput,4*IN_W*IN_H);
    FloatBuffer fb=depthInput.asFloatBuffer();
    float[] valid=new float[4];
    if(d.width<=0||d.height<=0||d.depth==null||(long)d.depth.length<(long)d.width*d.height)return null;
    boolean halve=(d.width==IN_W*2&&d.height==IN_H*2);
    for(int y=0;y<IN_H;y++){
      int sy=min(d.height-1,(int)((y+.5f)*d.height/IN_H));
      for(int x=0;x<IN_W;x++){
        int sx=min(d.width-1,(int)((x+.5f)*d.width/IN_W));
        float mm=0;
        if(halve){
          int xx=x*2,yy=y*2;
          int n=0;
          for(int oy=0;oy<2;oy++)for(int ox=0;ox<2;ox++){
            int idx=(yy+oy)*d.width+xx+ox;
            int raw=d.depth[idx]&0xffff;
            if(raw>0&&cal.sharedCalibration!=null)raw=cal.sharedCalibration.correctedDepthMm(idx,raw);
            if(raw>350&&raw<6000)valid[n++]=raw;
          }
          if(n>0){java.util.Arrays.sort(valid,0,n);mm=(n%2==1)?valid[n/2]:(valid[n/2-1]+valid[n/2])*.5f;}
        }else{
          int idx=sy*d.width+sx;int raw=d.depth[idx]&0xffff;
          if(raw>0&&cal.sharedCalibration!=null)raw=cal.sharedCalibration.correctedDepthMm(idx,raw);
          if(raw>350&&raw<6000)mm=raw;
        }
        fb.put(mm>350&&mm<6000?constrain((mm-2200.0f)/1800.0f,-1.0f,1.8f):-2.0f);
      }
    }
    fb.rewind();long[] shape={1,1,IN_H,IN_W};
    try(OnnxTensor in=OnnxTensor.createTensor(env,fb,shape)){
      HashMap<String,OnnxTensor> inputs=new HashMap<String,OnnxTensor>();inputs.put(inputName,in);
      try(OrtSession.Result result=session.run(inputs)){
        if(result.size()<1)return null;Object value=result.get("keypoints").orElseThrow(()->new IllegalArgumentException("Missing keypoints output")).getValue();if(!(value instanceof float[][][]))return null;
        float[][][] out=(float[][][])value;if(out.length!=1||out[0]==null||out[0].length!=KP)return null;for(float[] point:out[0])if(point==null||point.length!=4)return null;return out[0];
      }
    }
  }

  SkeletonPose3D buildPose(float[][] k,DepthFrame depth,long tick){
    SkeletonPose3D s=new SkeletonPose3D();s.poseSource="SynSkeleton.onnx";s.reason="acquiring_synskeleton";
    // Model layout: head,nose,earL,earR, shoulders, elbows, wrists, hips,
    // knees, ankles, then 21 left-hand and 21 right-hand landmarks.
    setModelJoint(s.head,k[0],depth,tick,cfg.bodyMinConfidence,"synskeleton-head");
    setModelJoint(s.leftShoulder,k[4],depth,tick,cfg.bodyMinConfidence,"synskeleton");setModelJoint(s.rightShoulder,k[5],depth,tick,cfg.bodyMinConfidence,"synskeleton");
    setModelJoint(s.leftElbow,k[6],depth,tick,cfg.bodyMinConfidence,"synskeleton");setModelJoint(s.rightElbow,k[7],depth,tick,cfg.bodyMinConfidence,"synskeleton");
    setModelJoint(s.leftWrist,k[8],depth,tick,cfg.wristMinConfidence,"synskeleton");setModelJoint(s.rightWrist,k[9],depth,tick,cfg.wristMinConfidence,"synskeleton");
    setModelJoint(s.leftHip,k[10],depth,tick,cfg.bodyMinConfidence,"synskeleton");setModelJoint(s.rightHip,k[11],depth,tick,cfg.bodyMinConfidence,"synskeleton");
    setModelJoint(s.leftKnee,k[12],depth,tick,cfg.bodyMinConfidence,"synskeleton");setModelJoint(s.rightKnee,k[13],depth,tick,cfg.bodyMinConfidence,"synskeleton");
    setModelJoint(s.leftAnkle,k[14],depth,tick,cfg.bodyMinConfidence,"synskeleton");setModelJoint(s.rightAnkle,k[15],depth,tick,cfg.bodyMinConfidence,"synskeleton");
    setHand(s.leftHandDetail,k,16,depth,tick);setHand(s.rightHandDetail,k,37,depth,tick);

    PVector candidate=s.torsoCenter();
    SkeletonPose3D prior=previous;
    if(candidate==null||lastTorso==null||PVector.dist(candidate,lastTorso)>=.40f
       ||tick<lastBodyTick||tick-lastBodyTick>cfg.bodyContinuityMs)prior=null;
    stabilizeLimbs(s,prior,tick);
    smoothObserved(s,prior);
    deriveMidpoint(s.shoulderCenter,s.leftShoulder,s.rightShoulder,.96f,"synskeleton-derived",tick);
    copyJoint(s.spineShoulder,s.shoulderCenter,.98f,"synskeleton-derived",tick);
    deriveMidpoint(s.hipCenter,s.leftHip,s.rightHip,.96f,"synskeleton-derived",tick);
    deriveBetween(s.spine,s.shoulderCenter,s.hipCenter,.55f,.93f,"synskeleton-derived",tick);
    derivePalmBodyJoint(s.leftHand,s.leftHandDetail,s.leftWrist,tick);derivePalmBodyJoint(s.rightHand,s.rightHandDetail,s.rightWrist,tick);
    deriveFoot(s.leftFoot,s.leftKnee,s.leftAnkle,tick);deriveFoot(s.rightFoot,s.rightKnee,s.rightAnkle,tick);
    copyFromHand(s.leftHandTip,s.leftHandDetail,12,.94f,tick);copyFromHand(s.rightHandTip,s.rightHandDetail,12,.94f,tick);
    copyFromHand(s.leftThumb,s.leftHandDetail,4,.94f,tick);copyFromHand(s.rightThumb,s.rightHandDetail,4,.94f,tick);

    s.leftHandDetail.updateConfidence();s.rightHandDetail.updateConfidence();
    int core=trackedCount(new SkeletonJoint3D[]{s.leftShoulder,s.rightShoulder,s.leftHip,s.rightHip});
    float torsoQ=meanConfidence(new SkeletonJoint3D[]{s.leftShoulder,s.rightShoulder,s.leftHip,s.rightHip,s.shoulderCenter,s.hipCenter,s.spine});
    s.torsoConfidence=torsoQ;s.upperBodyConfidence=meanConfidence(new SkeletonJoint3D[]{s.head,s.leftShoulder,s.rightShoulder,s.leftElbow,s.rightElbow,s.leftWrist,s.rightWrist});
    s.lowerBodyConfidence=meanConfidence(new SkeletonJoint3D[]{s.leftHip,s.rightHip,s.leftKnee,s.rightKnee,s.leftAnkle,s.rightAnkle});
    s.interactionConfidence=constrain(.55f*torsoQ+.45f*max(s.leftHandDetail.confidence,s.rightHandDetail.confidence),0,1);
    s.confidence=meanConfidence(s.canonicalJoints());
    PVector torso=s.torsoCenter();
    boolean continuous=torso!=null&&lastTorso!=null&&tick>=lastBodyTick
      &&tick-lastBodyTick<=cfg.bodyContinuityMs&&PVector.dist(torso,lastTorso)<.40f;
    boolean shoulders=s.leftShoulder.observed()&&s.rightShoulder.observed();
    boolean upper=shoulders&&(s.head.observed()||s.leftElbow.observed()||s.rightElbow.observed());
    boolean acquired=(core>=3||upper)&&torsoQ>=cfg.bodyMinConfidence;
    s.tracked=torso!=null&&(acquired||(continuous&&shoulders));
    if(s.tracked){
      if(!continuous||trackingId==0)trackingId=nextTrackingId++;
      if(acquired){lastBodyTick=tick;lastTorso=torso;}
      s.trackingId=trackingId;s.reason="tracked_synskeleton";derivePresentation(s,depth);
    }else{
      if(tick-lastBodyTick>cfg.bodyContinuityMs){trackingId=0;lastTorso=null;}
      s.reason="acquiring_synskeleton";
    }
    classifyPosture(s);return s;
  }

  void setModelJoint(SkeletonJoint3D j,float[] q,DepthFrame d,long tick,float minQ,String src){
    clearJoint(j);if(q==null||q.length<4)return;float conf=constrain(q[3],0,1),zmm=q[2];if(!Float.isFinite(conf)||!Float.isFinite(zmm)||!Float.isFinite(q[0])||!Float.isFinite(q[1])||conf<minQ||zmm<350||zmm>6000||q[0]<0||q[0]>1||q[1]<0||q[1]>1)return;
    int u=constrain(round(constrain(q[0],0,1)*(d.width-1)),0,d.width-1),v=constrain(round(constrain(q[1],0,1)*(d.height-1)),0,d.height-1);
    PVector xyz=cal.deproject(u,v,round(zmm));if(xyz==null||xyz.z<=0)return;PVector rgb=cal.projectWorldRgb(xyz);if(rgb==null)rgb=new PVector(u,v);
    j.set(rgb,xyz,conf,SkeletonJoint3D.TRACKED,src,tick);
  }
  void setHand(SkeletonHand3D h,float[][] k,int base,DepthFrame d,long tick){
    for(int i=0;i<HAND_KP;i++)setModelJoint(h.landmarks[i],k[base+i],d,tick,.11f,"synskeleton-hand");
    // No hand is synthesized. Palm exists only when current model landmarks support it.
    SkeletonJoint3D[] anchors={h.landmarks[0],h.landmarks[5],h.landmarks[9],h.landmarks[13],h.landmarks[17]};deriveAverage(h.palm,anchors,.88f,"synskeleton-palm",tick);
    h.source="SynSkeleton.onnx";h.updateConfidence();
  }
  void derivePalmBodyJoint(SkeletonJoint3D out,SkeletonHand3D hand,SkeletonJoint3D wrist,long tick){clearJoint(out);if(hand!=null&&hand.palm.tracked()){copyJoint(out,hand.palm,.98f,"synskeleton-palm",tick);return;}if(wrist!=null&&wrist.tracked())copyJoint(out,wrist,.82f,"synskeleton-wrist",tick);}
  void deriveFoot(SkeletonJoint3D out,SkeletonJoint3D knee,SkeletonJoint3D ankle,long tick){clearJoint(out);if(knee==null||ankle==null||!knee.tracked()||!ankle.tracked())return;PVector axis=PVector.sub(ankle.world,knee.world);if(axis.magSq()<1e-6f)return;axis.normalize();PVector xyz=PVector.add(ankle.world,PVector.mult(axis,.12f));PVector uv=cal.projectWorldRgb(xyz);if(uv==null)uv=cal.projectDepth(xyz);if(uv!=null)out.set(uv,xyz,min(knee.confidence,ankle.confidence)*.72f,SkeletonJoint3D.INFERRED,"synskeleton-derived",tick);}
  void copyFromHand(SkeletonJoint3D out,SkeletonHand3D h,int idx,float scale,long tick){clearJoint(out);if(h==null||idx<0||idx>=HAND_KP||!h.landmarks[idx].tracked())return;copyJoint(out,h.landmarks[idx],scale,"synskeleton-hand",tick);}

  void deriveMidpoint(SkeletonJoint3D out,SkeletonJoint3D a,SkeletonJoint3D b,float scale,String src,long tick){deriveBetween(out,a,b,.5f,scale,src,tick);}
  void deriveBetween(SkeletonJoint3D out,SkeletonJoint3D a,SkeletonJoint3D b,float t,float scale,String src,long tick){clearJoint(out);if(a==null||b==null||!a.tracked()||!b.tracked())return;PVector xyz=PVector.lerp(a.world,b.world,t),uv=cal.projectWorldRgb(xyz);if(uv==null)uv=cal.projectDepth(xyz);if(uv!=null)out.set(uv,xyz,min(a.confidence,b.confidence)*scale,SkeletonJoint3D.INFERRED,src,tick);}
  void deriveAverage(SkeletonJoint3D out,SkeletonJoint3D[] in,float scale,String src,long tick){clearJoint(out);PVector xyz=new PVector();float sum=0;int n=0;for(SkeletonJoint3D j:in)if(j!=null&&j.tracked()){float w=max(.05f,j.confidence);xyz.add(PVector.mult(j.world,w));sum+=w;n++;}if(n<2||sum<=0)return;xyz.div(sum);PVector uv=cal.projectWorldRgb(xyz);if(uv==null)uv=cal.projectDepth(xyz);if(uv!=null)out.set(uv,xyz,constrain((sum/n)*scale,0,1),SkeletonJoint3D.INFERRED,src,tick);}
  void copyJoint(SkeletonJoint3D out,SkeletonJoint3D src,float scale,String source,long tick){if(out==null||src==null||!src.tracked())return;out.set(src.image,src.world,src.confidence*scale,src.state,source,tick);}
  void clearJoint(SkeletonJoint3D j){if(j==null)return;j.confidence=0;j.state=SkeletonJoint3D.LOST;j.source="SynSkeleton.onnx";j.velocity.set(0,0,0);}

  void stabilizeLimbs(SkeletonPose3D s,SkeletonPose3D old,long tick){
    boolean continuity=old!=null&&old.tracked&&s.leftShoulder.observed()&&s.rightShoulder.observed()
      &&old.leftShoulder.tracked()&&old.rightShoulder.tracked()
      &&PVector.dist(old.leftShoulder.world,s.leftShoulder.world)<.35f
      &&PVector.dist(old.rightShoulder.world,s.rightShoulder.world)<.35f;
    if(!continuity)old=null;
    stabilizeSegment(s.leftShoulder,s.leftElbow,old==null?null:old.leftElbow,tick,.55f);
    stabilizeSegment(s.rightShoulder,s.rightElbow,old==null?null:old.rightElbow,tick,.55f);
    stabilizeSegment(s.leftElbow,s.leftWrist,old==null?null:old.leftWrist,tick,.50f);
    stabilizeSegment(s.rightElbow,s.rightWrist,old==null?null:old.rightWrist,tick,.50f);
    stabilizeSegment(s.leftHip,s.leftKnee,old==null?null:old.leftKnee,tick,.75f);
    stabilizeSegment(s.rightHip,s.rightKnee,old==null?null:old.rightKnee,tick,.75f);
    stabilizeSegment(s.leftKnee,s.leftAnkle,old==null?null:old.leftAnkle,tick,.72f);
    stabilizeSegment(s.rightKnee,s.rightAnkle,old==null?null:old.rightAnkle,tick,.72f);
  }
  void stabilizeSegment(SkeletonJoint3D parent,SkeletonJoint3D joint,SkeletonJoint3D old,long tick,float limit){
    if(!parent.tracked())return;
    if(joint.observed()){
      if(PVector.dist(parent.world,joint.world)<=limit)return;
      clearJoint(joint);
    }
    if(old==null||!old.tracked()||cfg.limbHoldMs<=0)return;
    long age=tick-old.lastObservedMs;
    if(age<=0||age>cfg.limbHoldMs||PVector.dist(parent.world,old.world)>limit)return;
    joint.set(old.image,old.world,old.confidence*.8f,SkeletonJoint3D.PREDICTED,"short-occlusion",tick);
    joint.lastObservedMs=old.lastObservedMs;
  }
  void smoothHands(SkeletonPose3D cur,SkeletonPose3D prev){
    if(prev==null)return;
    smoothHand(cur.leftHandDetail,prev.leftHandDetail);
    smoothHand(cur.rightHandDetail,prev.rightHandDetail);
  }
  void smoothHand(SkeletonHand3D cur,SkeletonHand3D prev){
    smoothJoint(cur.palm,prev.palm);
    for(int i=0;i<HAND_KP;i++)smoothJoint(cur.landmarks[i],prev.landmarks[i]);
  }
  void smoothObserved(SkeletonPose3D cur,SkeletonPose3D prev){
    if(prev==null)return;
    // Both arrays use the same fixed Kinect v2 joint order.
    SkeletonJoint3D[] joints=cur.bodyJoints(),prior=prev.bodyJoints();
    for(int i=0;i<joints.length;i++)smoothJoint(joints[i],prior[i]);
    if(!cfg.usesRgb())smoothHands(cur,prev);
  }

  void smoothJoint(SkeletonJoint3D joint,SkeletonJoint3D prior){
    if(joint==null||prior==null||!joint.observed()||!prior.observed())return;
    String name=joint.name;
    boolean finger=name.contains("thumb")||name.contains("index")||name.contains("middle")
                  ||name.contains("ring")||name.contains("pinky");
    float delta=PVector.dist(joint.world,prior.world);
    float alpha=finger?.62f:.54f;
    if(delta>.03f)alpha=constrain(.62f+delta*3,.62f,.96f);
    else if(delta<.008f)alpha=.24f;
    long dt=joint.lastObservedMs-prior.lastObservedMs;
    if(dt<=0||dt>250)return;
    if(dt>0)alpha=1-pow(1-alpha,constrain(dt/33.333f,.5f,3));
    PVector filtered=PVector.lerp(prior.world,joint.world,alpha);
    PVector uv=cal.projectWorldRgb(filtered);
    if(uv==null)uv=cal.projectDepth(filtered);
    if(uv!=null){
      joint.world.set(filtered);
      joint.image.set(uv);
    }
  }

  void derivePresentation(SkeletonPose3D s,DepthFrame d){
    int minX=d.width-1,minY=d.height-1,maxX=0,maxY=0,n=0;float z=0;
    for(SkeletonJoint3D j:s.canonicalJoints())if(j!=null&&j.tracked()&&j.world.z>0){PVector uv=cal.projectDepth(j.world);if(uv!=null){minX=min(minX,round(uv.x));maxX=max(maxX,round(uv.x));minY=min(minY,round(uv.y));maxY=max(maxY,round(uv.y));}z+=j.world.z;n++;}
    if(n>0){s.minX=constrain(minX,0,d.width-1);s.maxX=constrain(maxX,0,d.width-1);s.minY=constrain(minY,0,d.height-1);s.maxY=constrain(maxY,0,d.height-1);PVector center=s.torsoCenter();s.meanDepthM=center==null?z/n:center.z;s.clippedTop=s.minY<=4;s.clippedBottom=s.maxY>=d.height-5;}
    s.lowerBodyVisible=s.leftKnee.tracked()||s.rightKnee.tracked()||s.leftAnkle.tracked()||s.rightAnkle.tracked();
    if(s.leftShoulder.tracked()&&s.rightShoulder.tracked()){float px=PVector.dist(s.leftShoulder.image,s.rightShoulder.image);s.faceWidthPx=constrain(px*.36f,18,140);s.faceHeightPx=s.faceWidthPx*1.25f;}
  }
  void classifyPosture(SkeletonPose3D s){
    s.posture="unknown";s.postureConfidence=0;if(!s.hipCenter.tracked())return;
    float q=s.lowerBodyConfidence;if((s.leftKnee.tracked()&&s.leftAnkle.tracked())||(s.rightKnee.tracked()&&s.rightAnkle.tracked())){
      SkeletonJoint3D hip=s.leftKnee.tracked()?s.leftHip:s.rightHip,knee=s.leftKnee.tracked()?s.leftKnee:s.rightKnee,ankle=s.leftAnkle.tracked()?s.leftAnkle:s.rightAnkle;
      if(hip.tracked()&&knee.tracked()&&ankle.tracked()){PVector thigh=PVector.sub(knee.world,hip.world),shin=PVector.sub(ankle.world,knee.world);float bend=degrees(PVector.angleBetween(PVector.mult(thigh,-1),shin));if(bend<135){s.posture="seated";s.postureConfidence=constrain(q+.18f,0,1);}else{s.posture="standing";s.postureConfidence=constrain(q+.15f,0,1);}return;}
    }
    s.posture="standing";s.postureConfidence=constrain(s.torsoConfidence*.65f,0,1);
  }
  int trackedCount(SkeletonJoint3D[] a){int n=0;for(SkeletonJoint3D j:a)if(j!=null&&j.tracked())n++;return n;}
  float meanConfidence(SkeletonJoint3D[] a){float sum=0;int n=0;for(SkeletonJoint3D j:a)if(j!=null&&j.tracked()){sum+=j.confidence;n++;}return n==0?0:constrain(sum/n,0,1);}
  String shortError(Throwable e){String s=e==null?"unknown":e.getMessage();if(s==null||s.length()==0)s=e.getClass().getSimpleName();return s.length()>120?s.substring(0,120):s;}
}
