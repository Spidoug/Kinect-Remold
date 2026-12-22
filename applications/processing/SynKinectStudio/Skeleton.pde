// Shared ONNX tracking configuration for RGB-D and depth-only sessions.
class SkeletonConfig {
  String trackingMode="rgb";
  int limbHoldMs=260;
  float bodyMinConfidence=.14f,wristMinConfidence=.10f;
  float handAnchorM=.22f;
  int bodyContinuityMs=450;
  float handCropM=.37f,handMinPeak=.14f,handSearchFraction=.14f;
  boolean handsEnabled=true;
  float handMaxMotionM=.26f;
  int handMaxAgeMs=550,poseHoldMs=350;
  int handDepthToleranceMm=300,handMinPoints=4,syncPreviewMs=120;
  String handModelPath="data/skeleton/rtmpose-hand.onnx";
  String rgbModelPath="data/skeleton/movenet.onnx";
  String depthModelPath="data/skeleton/SynSkeleton.onnx";
  int minDepthMm=550,maxDepthMm=3800;
  boolean floorEnabled=true;float floorInlierM=0.018f,floorMaxTiltDeg=25.0f,floorMinDepthSpreadM=0.22f;int floorRefreshFrames=15;
  int presentationCloudSampleStep=2;
  float torsoRadiusM=.16f,viewDeadbandM=.012f;
  int viewResponseMs=150;
  float presentationCloudArmReserveM=1.02f,presentationCloudDepthReserveM=0.62f,presentationCloudTrackedSupportM=0.078f;
  boolean usesRgb(){return "rgb".equals(trackingMode);}
  void load(File file){
    ConfigRules r=studio.services.configRules;Properties p=r.load(file,"skeleton");
    String selected=p.getProperty("tracking.mode",trackingMode).trim().toLowerCase(java.util.Locale.ROOT);
    if(!selected.equals("rgb")&&!selected.equals("depth"))throw new IllegalArgumentException("tracking.mode must be rgb or depth");
    trackingMode=selected;
    bodyMinConfidence=r.decimal(p,"tracking.bodyMinConfidence",bodyMinConfidence,.10f,.60f);
    wristMinConfidence=r.decimal(p,"tracking.wristMinConfidence",wristMinConfidence,.08f,.60f);
    handAnchorM=r.decimal(p,"tracking.handAnchorM",handAnchorM,.08f,.30f);
    bodyContinuityMs=r.integer(p,"tracking.bodyContinuityMs",bodyContinuityMs,0,1000);
    limbHoldMs=r.integer(p,"tracking.limbHoldMs",limbHoldMs,0,350);
    handsEnabled=r.flag(p,"tracking.handsEnabled",handsEnabled);
    handModelPath=p.getProperty("tracking.handModel",handModelPath).trim();
    if(handsEnabled&&handModelPath.isEmpty())throw new IllegalArgumentException("Missing tracking.handModel");
    handDepthToleranceMm=r.integer(p,"tracking.handDepthToleranceMm",handDepthToleranceMm,40,400);
    handMinPoints=r.integer(p,"tracking.handMinPoints",handMinPoints,4,21);
    handSearchFraction=r.decimal(p,"tracking.handSearchFraction",handSearchFraction,.03f,.20f);
    handMaxAgeMs=r.integer(p,"tracking.handMaxAgeMs",handMaxAgeMs,30,700);
    handMaxMotionM=r.decimal(p,"tracking.handMaxMotionM",handMaxMotionM,.02f,.30f);
    poseHoldMs=r.integer(p,"tracking.poseHoldMs",poseHoldMs,50,1000);
    syncPreviewMs=r.integer(p,"tracking.syncPreviewMs",syncPreviewMs,0,500);
    handCropM=r.decimal(p,"tracking.handCropM",handCropM,.20f,.50f);
    handMinPeak=r.decimal(p,"tracking.handMinPeak",handMinPeak,.05f,1.0f);
    rgbModelPath=p.getProperty("tracking.rgbModel",rgbModelPath).trim();
    depthModelPath=p.getProperty("tracking.depthModel",depthModelPath).trim();
    if(rgbModelPath.isEmpty()||depthModelPath.isEmpty())throw new IllegalArgumentException("Tracking model paths cannot be empty");
    minDepthMm=r.integer(p,"vision.minDepthMm",minDepthMm,300,6000);maxDepthMm=r.integer(p,"vision.maxDepthMm",maxDepthMm,minDepthMm+100,8000);
    floorEnabled=r.flag(p,"floor.enabled",floorEnabled);
    floorInlierM=r.decimal(p,"floor.inlierM",floorInlierM,0.004f,0.08f);floorMaxTiltDeg=r.decimal(p,"floor.maxTiltDeg",floorMaxTiltDeg,3.0f,60.0f);
    floorRefreshFrames=r.integer(p,"floor.refreshFrames",floorRefreshFrames,1,600);
    floorMinDepthSpreadM=r.decimal(p,"floor.minDepthSpreadM",floorMinDepthSpreadM,0,2);
    torsoRadiusM=r.decimal(p,"view.torsoRadiusM",torsoRadiusM,.06f,.30f);
    viewDeadbandM=r.decimal(p,"view.deadbandM",viewDeadbandM,0,.05f);
    viewResponseMs=r.integer(p,"view.responseMs",viewResponseMs,10,600);
    presentationCloudSampleStep=r.integer(p,"cloud.sampleStep",presentationCloudSampleStep,1,6);
    presentationCloudArmReserveM=r.decimal(p,"cloud.armReserveM",presentationCloudArmReserveM,.55f,1.60f);
    presentationCloudDepthReserveM=r.decimal(p,"cloud.depthReserveM",presentationCloudDepthReserveM,.25f,1.20f);
    presentationCloudTrackedSupportM=r.decimal(p,"cloud.trackedSupportM",presentationCloudTrackedSupportM,.02f,.20f);
  }
}

class SkeletonLibrary {
  private SkeletonConfig config;
  synchronized SkeletonConfig configuration(){
    if(config==null){config=new SkeletonConfig();config.load(studio.services.paths.resource("skeleton","config.properties"));
      }
    return config;
  }
  // The configured ONNX backend is shared by all body-tracking modules.
  // RGB uses synchronized RGB-D; depth uses metric depth alone.
  SkeletonProcessingSession createSession(Calibration calibration,RgbDepthRegistration registration,KinectSource source){return new SkeletonProcessingSession(configuration(),calibration,registration,source);}
}

class SkeletonModuleFrame {
  final SkeletonPose3D pose;final PointCloud bodyCloud;final long frameNumber;
  SkeletonModuleFrame(SkeletonPose3D pose,PointCloud cloud,long frameNumber){this.pose=pose;this.bodyCloud=cloud;this.frameNumber=frameNumber;}
}

class SkeletonProcessingSession {
  final SkeletonConfig cfg;final SynSkeletonOnnxTracker model;final SkeletonCalibration3D cal;final SkeletonFloorModel floor;
  SkeletonProcessingSession(SkeletonConfig cfg,Calibration calibration,RgbDepthRegistration registration,KinectSource source){this.cfg=cfg;cal=new SkeletonCalibration3D(calibration,registration);model=new SynSkeletonOnnxTracker(cfg,calibration,registration,source);floor=new SkeletonFloorModel(cfg);}
  final BodyReference reference=new BodyReference();
  void reset(){model.reset();floor.reset();reference.reset();}
  SkeletonFloorModel floorModel(){return floor;}
  String statusReason(){return model==null?"synskeleton_model_missing":model.status();}
  SkeletonModuleFrame process(DepthFrame depth,InfraredFrame infrared,long tick){return process(depth,infrared,null,tick);}
  SkeletonModuleFrame process(DepthFrame depth,InfraredFrame infrared,RawRgbFrame rgb,long tick){
    if(depth==null||depth.depth==null)return new SkeletonModuleFrame(new SkeletonPose3D(),new PointCloud(1),-1);
    floor.update(depth,cal);SkeletonPose3D pose=cfg.usesRgb()?model.trackRgb(depth,rgb,tick):model.track(depth,tick);if(pose!=null)pose.updateOrientations();
    PointCloud cloud=bodyCloud(depth,pose);
    if(pose!=null&&pose.tracked)reference.update(pose,cloud,tick,cfg);
    return new SkeletonModuleFrame(pose,cloud,depth.frameNumber);
  }
  // The 3D cloud is selected around the current neural skeleton. It is presentation
  // evidence only and never feeds a second pose solver.
  PointCloud bodyCloud(DepthFrame frame,SkeletonPose3D pose){
    if(frame==null||frame.depth==null||pose==null||!pose.tracked||cal==null)return new PointCloud(1);
    PointCloud cloud=new PointCloud(22000);
    // Reject background before allocating a point and evaluating all body segments.
    float near=Float.POSITIVE_INFINITY,far=Float.NEGATIVE_INFINITY;
    for(SkeletonJoint3D j:pose.bodyJoints())if(j.tracked()){
      near=min(near,j.world.z);far=max(far,j.world.z);
    }
    float margin=max(cfg.presentationCloudDepthReserveM,.19f+cfg.presentationCloudTrackedSupportM);
    near=min(near,pose.meanDepthM)-margin;far=max(far,pose.meanDepthM)+margin;
    float[][] rays=cal.sharedCalibration.rays();
    if(frame.width!=cal.sharedCalibration.depthWidth||frame.height!=cal.sharedCalibration.depthHeight)return cloud;
    BodySupport support=new BodySupport(pose,cfg.presentationCloudTrackedSupportM);
    PVector q=new PVector();
    int step=max(1,cfg.presentationCloudSampleStep),w=frame.width,h=frame.height;
    for(int y=0;y<h;y+=step)for(int x=0;x<w;x+=step){int idx=y*w+x;if(idx<0||idx>=frame.depth.length)continue;int mm=frame.depth[idx]&0xffff;
      if(mm>0&&cal.sharedCalibration!=null)mm=cal.sharedCalibration.correctedDepthMm(idx,mm);if(mm<cfg.minDepthMm||mm>cfg.maxDepthMm)continue;
      float z=mm*cal.sharedCalibration.depthScale;
      if(z<near||z>far)continue;
      q.set(rays[0][idx]*z,rays[1][idx]*z,z);
      float distance=support.distance(q);
      if(bodyCloudSupport(q,pose,distance))cloud.add(q.copy(),0xff58c7f3,bodyCloudConfidence(q,pose,distance));
    }return cloud;
  }
  // Build the tracked capsules once per pose. Outside their expanded bounds
  // the point can only qualify through the existing arm/torso discovery test.
  class BodySupport {
    final ArrayList<Capsule> bones=new ArrayList<>();
    final float tolerance;
    BodySupport(SkeletonPose3D s,float tolerance){
      this.tolerance=tolerance;
      add(s.head,s.head,.13f);
      add(s.head,s.shoulderCenter,.105f);
      add(s.shoulderCenter,s.spine,.17f);
      add(s.spine,s.hipCenter,.19f);
      add(s.leftShoulder,s.rightShoulder,.13f);
      add(s.leftHip,s.rightHip,.14f);
      limb(s.leftShoulder,s.leftElbow,s.leftWrist,s.leftHand);
      limb(s.rightShoulder,s.rightElbow,s.rightWrist,s.rightHand);
      limb(s.leftHip,s.leftKnee,s.leftAnkle,s.leftFoot);
      limb(s.rightHip,s.rightKnee,s.rightAnkle,s.rightFoot);
    }
    void limb(SkeletonJoint3D a,SkeletonJoint3D b,SkeletonJoint3D c,SkeletonJoint3D d){
      add(a,b,.095f);add(b,c,.095f);add(c,d,.095f);
    }
    void add(SkeletonJoint3D a,SkeletonJoint3D b,float radius){
      if(a.tracked()&&b.tracked())bones.add(new Capsule(a.world,b.world,radius,tolerance));
    }
    float distance(PVector p){
      float nearest=Float.POSITIVE_INFINITY;
      for(int i=0;i<bones.size();i++){
        nearest=min(nearest,bones.get(i).distance(p));
        if(nearest<=0)return 0;
      }
      return nearest;
    }
  }
  class Capsule {
    final PVector a;
    final float dx,dy,dz,inverseLengthSquared,radius,x0,y0,z0,x1,y1,z1;
    Capsule(PVector a,PVector b,float radius,float tolerance){
      this.a=a;this.radius=radius;
      dx=b.x-a.x;dy=b.y-a.y;dz=b.z-a.z;
      float squared=dx*dx+dy*dy+dz*dz;
      inverseLengthSquared=squared<1e-8f?0:1/squared;
      float margin=radius+tolerance;
      x0=min(a.x,b.x)-margin;x1=max(a.x,b.x)+margin;
      y0=min(a.y,b.y)-margin;y1=max(a.y,b.y)+margin;
      z0=min(a.z,b.z)-margin;z1=max(a.z,b.z)+margin;
    }
    float distance(PVector p){
      if(p.x<x0||p.x>x1||p.y<y0||p.y>y1||p.z<z0||p.z>z1)return Float.POSITIVE_INFINITY;
      float x=p.x-a.x,y=p.y-a.y,z=p.z-a.z;
      float t=constrain((x*dx+y*dy+z*dz)*inverseLengthSquared,0,1);
      x-=t*dx;y-=t*dy;z-=t*dz;
      return sqrt(x*x+y*y+z*z)-radius;
    }
  }
  boolean bodyCloudSupport(PVector p,SkeletonPose3D s,float d){if(d<=cfg.presentationCloudTrackedSupportM)return true;SkeletonJoint3D root=s.spine!=null&&s.spine.tracked()?s.spine:s.hipCenter;if(root==null||!root.tracked())return false;float dz=abs(p.z-s.meanDepthM);if(dz>cfg.presentationCloudDepthReserveM)return false;float armReach=constrain(cfg.presentationCloudArmReserveM*.82f,.58f,.90f);float left=s.leftShoulder!=null&&s.leftShoulder.tracked()?PVector.dist(p,s.leftShoulder.world):Float.POSITIVE_INFINITY,right=s.rightShoulder!=null&&s.rightShoulder.tracked()?PVector.dist(p,s.rightShoulder.world):Float.POSITIVE_INFINITY;float shoulderReach=min(left,right),hipY=s.hipCenter!=null&&s.hipCenter.tracked()?s.hipCenter.world.y:root.world.y+.42f;boolean armDiscovery=shoulderReach<=armReach&&p.y<=hipY+.18f;float dx=abs(p.x-root.world.x),shoulderY=s.shoulderCenter!=null&&s.shoulderCenter.tracked()?s.shoulderCenter.world.y:root.world.y-.28f;boolean coreDiscovery=dx<=.34f&&p.y>=shoulderY-.22f&&p.y<=hipY+.16f&&dz<=cfg.presentationCloudDepthReserveM*.62f;return armDiscovery||coreDiscovery;}
  float bodyCloudConfidence(PVector p,SkeletonPose3D s,float d){d=max(0,d);if(d<=cfg.presentationCloudTrackedSupportM)return constrain(1.0f-d/max(.001f,cfg.presentationCloudTrackedSupportM),.34f,1.0f);SkeletonJoint3D root=s.spine!=null&&s.spine.tracked()?s.spine:s.hipCenter;if(root==null||!root.tracked())return .16f;float depth=abs(p.z-s.meanDepthM)/max(.1f,cfg.presentationCloudDepthReserveM);return constrain(.46f-.14f*depth,.16f,.46f);}
}

class JointQuaternion {
  float x=0,y=0,z=0,w=1,confidence=0;
  JointQuaternion set(float qx,float qy,float qz,float qw,float qc){x=qx;y=qy;z=qz;w=qw;confidence=constrain(qc,0,1);normalize();return this;}
  void identity(){x=0;y=0;z=0;w=1;confidence=0;}
  void normalize(){float n=sqrt(x*x+y*y+z*z+w*w);if(n<1e-7f){x=0;y=0;z=0;w=1;return;}x/=n;y/=n;z/=n;w/=n;}
  JointQuaternion fromTo(PVector from,PVector to,float confidence){
    JointQuaternion q=new JointQuaternion();if(from==null||to==null||from.magSq()<1e-8f||to.magSq()<1e-8f)return q;
    PVector a=from.copy().normalize(),b=to.copy().normalize();float d=constrain(a.dot(b),-1,1);
    if(d<-0.9999f){PVector axis=abs(a.x)<.8f?a.cross(new PVector(1,0,0)):a.cross(new PVector(0,1,0));if(axis.magSq()<1e-8f)axis=new PVector(0,0,1);axis.normalize();return q.set(axis.x,axis.y,axis.z,0,confidence);}
    PVector c=a.cross(b);return q.set(c.x,c.y,c.z,1.0f+d,confidence);
  }
}

class SkeletonJoint3D {
  static final int LOST=0,INFERRED=1,TRACKED=2,PREDICTED=3,OCCLUDED=4;
  final String name;PVector image=new PVector(),world=new PVector(),velocity=new PVector();final JointQuaternion orientation=new JointQuaternion();float confidence=0;
  int state=LOST;long lastObservedMs=0;String source="none";
  SkeletonJoint3D(String n){name=n;}
  SkeletonJoint3D set(PVector uv,PVector xyz,float q,int s){return set(uv,xyz,q,s,"fusion",millis64());}
  SkeletonJoint3D set(PVector uv,PVector xyz,float q,int s,String src,long tick){
    if(uv!=null)image.set(uv);if(xyz!=null){if(lastObservedMs>0&&tick>lastObservedMs){float dt=max(.001f,(tick-lastObservedMs)/1000.0f);PVector measured=PVector.sub(xyz,world);measured.div(dt);velocity=PVector.lerp(velocity,measured,.28f);}world.set(xyz);}
    confidence=constrain(q,0,1);state=s;source=src==null?"fusion":src;if(s==TRACKED||s==INFERRED)lastObservedMs=tick;return this;
  }
  boolean tracked(){return state>LOST&&confidence>0;}
  boolean observed(){return state==TRACKED||state==INFERRED;}
}

// Canonical hand topology follows the 21-landmark convention used by modern hand
// trackers: wrist + four joints for each of thumb/index/middle/ring/pinky.  The
// wrist aliases the body wrist conceptually but remains independent so a neural
// hand provider can be fused/rejected without corrupting the body solution.
class SkeletonHand3D {
  static final int LANDMARKS=21;final String side;final SkeletonJoint3D[] landmarks=new SkeletonJoint3D[LANDMARKS];
  // Palm is intentionally separate from the 21 finger topology. This means a hand
  // can be identified and used by Interactivity even when no individual finger
  // landmark is available.
  final SkeletonJoint3D palm;
  float confidence=0;String gesture="unknown",source="none";boolean visible=false;int fingerCount=0;
  SkeletonHand3D(String s){side=s;palm=new SkeletonJoint3D(side+"_palm");String[] n={"wrist","thumb_cmc","thumb_mcp","thumb_ip","thumb_tip","index_mcp","index_pip","index_dip","index_tip","middle_mcp","middle_pip","middle_dip","middle_tip","ring_mcp","ring_pip","ring_dip","ring_tip","pinky_mcp","pinky_pip","pinky_dip","pinky_tip"};for(int i=0;i<LANDMARKS;i++)landmarks[i]=new SkeletonJoint3D(side+"_"+n[i]);}
  SkeletonJoint3D wrist(){return landmarks[0];}SkeletonJoint3D thumbTip(){return landmarks[4];}SkeletonJoint3D indexTip(){return landmarks[8];}
  SkeletonJoint3D middleTip(){return landmarks[12];}SkeletonJoint3D ringTip(){return landmarks[16];}SkeletonJoint3D pinkyTip(){return landmarks[20];}
  boolean handTracked(){return palm.tracked()||wrist().tracked();}
  boolean fingersTracked(){return fingerCount>0;}
  void updateConfidence(){int[] tips={4,8,12,16,20};float anchor=0;int an=0;if(wrist().tracked()){anchor+=wrist().confidence;an++;}if(palm.tracked()){anchor+=palm.confidence;an++;}anchor=an==0?0:anchor/an;float tipSum=0;fingerCount=0;for(int i:tips)if(landmarks[i].observed()){tipSum+=landmarks[i].confidence;fingerCount++;}float tipQ=fingerCount==0?0:tipSum/fingerCount;confidence=constrain(fingerCount==0?anchor*.94f:.68f*anchor+.32f*tipQ,0,1);visible=handTracked();}
}

// Estimate the central chest surface once per solved frame. The viewport
// consumes this reference without feeding filtered values back to tracking.
class BodyReference {
  long identity=-1,lastTick;
  PVector center;
  float[] samples=new float[0];
  void reset(){center=null;identity=-1;lastTick=0;}
  float follow(float current,float target,float dt,SkeletonConfig cfg){
    float d=abs(target-current);
    if(d<=cfg.viewDeadbandM)return current;
    float speed=max(1,d/cfg.torsoRadiusM);
    return lerp(current,target,1-exp(-dt*speed/cfg.viewResponseMs));
  }
  void update(SkeletonPose3D pose,PointCloud cloud,long tick,SkeletonConfig cfg){
    PVector base=pose.torsoCenter();
    if(base==null)return;
    float radius=cfg.torsoRadiusM;
    int count=0;
    if(cloud!=null){
      if(samples.length<cloud.size())samples=new float[cloud.size()];
      for(PVector p:cloud.points){
        if(abs(p.x-base.x)<=radius&&abs(p.y-base.y)<=radius
            &&abs(p.z-base.z)<=cfg.presentationCloudDepthReserveM) samples[count++]=p.z;
      }
    }
    if(count>=9){
      Arrays.sort(samples,0,count);
      base.z=samples[count/2];
    }
    long dt=tick-lastTick;
    if(center==null||identity!=pose.trackingId||dt<=0||dt>cfg.poseHoldMs){
      center=base;
    }else{
      center.x=follow(center.x,base.x,dt,cfg);
      center.y=follow(center.y,base.y,dt,cfg);
      center.z=follow(center.z,base.z,dt,cfg);
    }
    lastTick=tick;identity=pose.trackingId;
    pose.viewCenter=center.copy();pose.meanDepthM=center.z;
  }
}

class SkeletonPose3D {
  PVector viewCenter;
  PVector torsoCenter(){
    if(leftShoulder.tracked()&&rightShoulder.tracked()){
      PVector chest=PVector.lerp(leftShoulder.world,rightShoulder.world,.5f);
      chest.y+=.16f;
      return chest;
    }
    if(spine.tracked())return spine.world.copy();
    if(hipCenter.tracked())return hipCenter.world.copy().add(0,-.28f,0);
    if(leftShoulder.tracked())return leftShoulder.world.copy().add(-.17f,.16f,0);
    if(rightShoulder.tracked())return rightShoulder.world.copy().add(.17f,.16f,0);
    return null;
  }
  boolean tracked=false;long trackingId=0;float confidence=0,torsoConfidence=0,upperBodyConfidence=0,interactionConfidence=0;
  String reason="searching",posture="unknown";int minX,minY,maxX,maxY;float meanDepthM=0,faceWidthPx=0,faceHeightPx=0,postureConfidence=0;
  boolean lowerBodyVisible=false;

  boolean clippedTop=false,clippedBottom=false;
  // Remold body topology keeps explicit shoulder-center and hip-center anchors.
  SkeletonJoint3D head=new SkeletonJoint3D("head"),shoulderCenter=new SkeletonJoint3D("shoulder_center"),spine=new SkeletonJoint3D("spine");

  SkeletonJoint3D leftShoulder=new SkeletonJoint3D("left_shoulder"),rightShoulder=new SkeletonJoint3D("right_shoulder"),leftElbow=new SkeletonJoint3D("left_elbow"),
  rightElbow=new SkeletonJoint3D("right_elbow"),leftWrist=new SkeletonJoint3D("left_wrist"),rightWrist=new SkeletonJoint3D("right_wrist"),leftHand=new SkeletonJoint3D("left_hand"),
  rightHand=new SkeletonJoint3D("right_hand");
  SkeletonJoint3D hipCenter=new SkeletonJoint3D("hip_center"),leftHip=new SkeletonJoint3D("left_hip"),rightHip=new SkeletonJoint3D("right_hip"),leftKnee=new SkeletonJoint3D("left_knee"),
  rightKnee=new SkeletonJoint3D("right_knee"),leftAnkle=new SkeletonJoint3D("left_ankle"),rightAnkle=new SkeletonJoint3D("right_ankle"),leftFoot=new SkeletonJoint3D("left_foot"),
  rightFoot=new SkeletonJoint3D("right_foot");
  // Kinect v2 native superset. These remain optional on Kinect v1 geometric tracking.
  SkeletonJoint3D spineShoulder=new SkeletonJoint3D("spine_shoulder"),leftHandTip=new SkeletonJoint3D("left_hand_tip"),rightHandTip=new SkeletonJoint3D("right_hand_tip"),
    leftThumb=new SkeletonJoint3D("left_thumb"),rightThumb=new SkeletonJoint3D("right_thumb");
  final SkeletonHand3D leftHandDetail=new SkeletonHand3D("left"),rightHandDetail=new SkeletonHand3D("right");
  String poseSource="depth-fusion";float lowerBodyConfidence=0;
  boolean torsoTracked(){return shoulderCenter.tracked()&&spine.tracked()&&hipCenter.tracked()&&leftShoulder.tracked()&&rightShoulder.tracked();
    }
  SkeletonJoint3D[] kinectV2_25(){return new SkeletonJoint3D[]{spine,spineShoulder,shoulderCenter,head,leftShoulder,leftElbow,leftWrist,leftHand,rightShoulder,rightElbow,rightWrist,rightHand,leftHip,leftKnee,leftAnkle,leftFoot,rightHip,rightKnee,rightAnkle,rightFoot,hipCenter,leftHandTip,leftThumb,rightHandTip,rightThumb};}
  SkeletonJoint3D[] bodyJoints(){return kinectV2_25();}
  SkeletonJoint3D[] canonicalJoints(){ArrayList<SkeletonJoint3D> out=new ArrayList<SkeletonJoint3D>();Collections.addAll(out,bodyJoints());out.add(leftHandDetail.palm);out.add(rightHandDetail.palm);Collections.addAll(out,leftHandDetail.landmarks);Collections.addAll(out,rightHandDetail.landmarks);return out.toArray(new SkeletonJoint3D[out.size()]);}
  void orientBone(SkeletonJoint3D parent,SkeletonJoint3D child){
    if(parent==null||child==null||!parent.tracked()||!child.tracked()){if(parent!=null)parent.orientation.identity();return;}
    PVector d=PVector.sub(child.world,parent.world);float c=min(parent.confidence,child.confidence);JointQuaternion q=parent.orientation.fromTo(new PVector(0,1,0),d,c);parent.orientation.set(q.x,q.y,q.z,q.w,c);
  }
  void updateOrientations(){
    for(SkeletonJoint3D j:canonicalJoints())if(j!=null)j.orientation.identity();
    orientBone(hipCenter,spine);orientBone(spine,shoulderCenter);orientBone(shoulderCenter,head);
    orientBone(shoulderCenter,leftShoulder);orientBone(leftShoulder,leftElbow);orientBone(leftElbow,leftWrist);orientBone(leftWrist,leftHand);
    orientBone(shoulderCenter,rightShoulder);orientBone(rightShoulder,rightElbow);orientBone(rightElbow,rightWrist);orientBone(rightWrist,rightHand);
    orientBone(hipCenter,leftHip);orientBone(leftHip,leftKnee);orientBone(leftKnee,leftAnkle);orientBone(leftAnkle,leftFoot);
    orientBone(hipCenter,rightHip);orientBone(rightHip,rightKnee);orientBone(rightKnee,rightAnkle);orientBone(rightAnkle,rightFoot);
    orientBone(spineShoulder,leftShoulder);orientBone(spineShoulder,rightShoulder);orientBone(leftHand,leftHandTip);orientBone(rightHand,rightHandTip);
    orientHand(leftHandDetail);orientHand(rightHandDetail);
  }
  void orientHand(SkeletonHand3D h){if(h==null)return;int[][] bones={{0,1},{1,2},{2,3},{3,4},{0,5},{5,6},{6,7},{7,8},{0,9},{9,10},{10,11},{11,12},{0,13},{13,14},{14,15},{15,16},{0,17},{17,18},{18,19},{19,20}};for(int[] b:bones)orientBone(h.landmarks[b[0]],h.landmarks[b[1]]);}
}
class SkeletonCalibration3D {
  final Calibration sharedCalibration;final RgbDepthRegistration sharedRegistration;

  SkeletonCalibration3D(Calibration cal,RgbDepthRegistration reg){sharedCalibration=cal;
    sharedRegistration=reg;}
  // Pixel index uses the device's actual depth frame size (640x480 on Kinect 360, 512x424 on Kinect One).
  int pixelIndex(int u,int v){int w=max(1,sharedCalibration.depthWidth),h=max(1,sharedCalibration.depthHeight);return constrain(v,0,h-1)*w+constrain(u,0,w-1);}
  PVector deproject(int u,int v,int mm){int i=pixelIndex(u,v);float z=mm*sharedCalibration.depthScale;
    return new PVector(sharedRegistration.pointX(i,z),sharedRegistration.pointY(i,z),z);
    }
  PVector projectRgb(int u,int v,int mm){int i=pixelIndex(u,v);float z=mm*sharedCalibration.depthScale;
    RgbProjection q=new RgbProjection();sharedRegistration.project(i,z,q,0,0);return q.valid?new PVector(q.u,q.v):null;
    }
  // Exact inverse of deproject: forward Brown-Conrady distortion, then intrinsics and the
  // same pixel-centre/shift convention used to build the undistorted ray table.
  PVector projectDepth(PVector world){if(world==null||world.z<=0.001f)return null;float[] uv=new float[2];
    return sharedCalibration.projectToPixel(world.x,world.y,world.z,uv)?new PVector(uv[0],uv[1]):null;
    }
  PVector projectWorldRgb(PVector world){PVector d=projectDepth(world);if(d==null)return null;
    int mm=round(world.z/max(1e-9f,sharedCalibration.depthScale));return projectRgb(round(d.x),round(d.y),mm);
    }
}

// SynSkeleton segments the metric-depth person component used by the native Body3D solver.
// Pose joints are solved volumetrically in calibrated 3D and then refined by temporal and
// anthropometric constraints; no silhouette/geodesic pose solver remains.
// The body solver publishes the current Remold metric joint model directly.
class SkeletonFloorModel {
  final SkeletonConfig cfg;final Random random=new Random(0xF100F);
  boolean valid=false;float nx,ny,nz,d;int framesSinceEstimate=1<<20,inliers=0;
  int gravityMisses=0;
  PVector up=null; // accelerometer "up" in camera coordinates, also when no floor is visible
  SkeletonFloorModel(SkeletonConfig c){cfg=c;}
  PVector upVector(){return valid?new PVector(nx,ny,nz):(up!=null?up.copy():null);}
  void reset(){valid=false;framesSinceEstimate=1<<20;}
  float height(PVector p){return nx*p.x+ny*p.y+nz*p.z+d;}
  // With a reliable accelerometer the floor normal is gravity; the offset is the
  // lowest well-populated height mode (a histogram along gravity, 1 cm bins). This
  // is immune to feet, furniture and wall bases that bias a plane fit upward.
  boolean estimateFromGravity(PVector g,float[] xs,float[] ys,float[] zs,int n){
    float ux=-g.x,uy=-g.y,uz=-g.z;if(uy>0){ux=-ux;uy=-uy;uz=-uz;} // up in camera coordinates (camera Y points down)
    // camera Y is down, so "up" has negative Y. Accelerometer reports the reaction to gravity (up) or gravity itself depending on the driver: normalise.
    float bin=.01f,minH=-3.0f;int bins=300;float[] hist=new float[bins];
    for(int i=0;i<n;i++){float h=ux*xs[i]+uy*ys[i]+uz*zs[i];int b=(int)((h-minH)/bin);if(b<0||b>=bins)continue;hist[b]+=1;}
    float total=0,maxc=0;for(float c:hist){total+=c;maxc=max(maxc,c);}
    float need=max(40,n*.035f);int peak=-1;
    // floor = lowest bin (smoothed over 3 bins) that holds a significant population
    for(int b=1;b<bins-1;b++){float c=hist[b-1]+hist[b]+hist[b+1];if(c>=need&&c>=hist[b]*1.0f){ // walk to the local maximum
        int k=b;while(k+1<bins-1&&hist[k]+hist[k+1]+hist[k+2]>hist[k-1]+hist[k]+hist[k+1])k++;peak=k;break;}}
    if(peak<0)return false;
    float centre=minH+(peak+.5f)*bin;
    for(int pass=0;pass<3;pass++){double sum=0;int k=0;float band=pass==0?.04f:.025f;
      for(int i=0;i<n;i++){float h=ux*xs[i]+uy*ys[i]+uz*zs[i];if(abs(h-centre)<=band+.002f*zs[i]*zs[i]){sum+=h;k++;}}
      if(k<20)return false;centre=(float)(sum/k);}
    // A floor is an extended horizontal surface: its points spread along the viewing
    // direction. A horizontal slice of a body, a table edge or the bottom of a wall
    // does not, so without a visible floor no plane is reported.
    {float fx=0,fz=1;float h0=ux*0+uy*0+uz*1;fx=0-ux*h0;float fy=0-uy*h0;fz=1-uz*h0;float fm=sqrt(fx*fx+fy*fy+fz*fz);fx/=fm;fy/=fm;fz/=fm;
      double m1=0,m2=0;int k=0;for(int i=0;i<n;i++){float h=ux*xs[i]+uy*ys[i]+uz*zs[i];if(abs(h-centre)>.03f+.002f*zs[i]*zs[i])continue;double f=fx*xs[i]+fy*ys[i]+fz*zs[i];m1+=f;m2+=f*f;k++;}
      if(k<20)return false;double var=m2/k-(m1/k)*(m1/k);if(Math.sqrt(Math.max(0,var))<cfg.floorMinDepthSpreadM)return false;}
    // plane: height(p) = up.p - centre  (positive above the floor)
    float bd=-centre;if(bd<.2f||bd>2.8f)return false;
    if(valid&&abs(d-bd)<.05f){d=lerp(d,bd,.35f);}else d=bd;
    nx=ux;ny=uy;nz=uz;inliers=(int)(hist[peak]);valid=true;return true;
  }
  void update(DepthFrame depth,SkeletonCalibration3D cal){
    if(!cfg.floorEnabled||depth==null||cal==null)return;
    if(++framesSinceEstimate<(valid?cfg.floorRefreshFrames:5))return;
    framesSinceEstimate=0;
    int w=depth.width,h=depth.height,step=8,cap=(w/step+1)*(h/step+1);
    float[] xs=new float[cap],ys=new float[cap],zs=new float[cap];int n=0;
    for(int v=step/2;v<h;v+=step)for(int u=step/2;u<w;u+=step){int mm=depth.depth[v*w+u]&0xffff;if(mm<cfg.minDepthMm||mm>cfg.maxDepthMm+1500)continue;
      PVector q=cal.deproject(u,v,mm);if(q==null)continue;xs[n]=q.x;ys[n]=q.y;zs[n]=q.z;n++;}
    if(n<120)return;
    PVector g=depth.motion!=null&&depth.motion.gravityReliable()?depth.motion.gravityUnit():null;
    if(g!=null){up=g.copy();if(up.y>0)up.mult(-1);}
    // With gravity the histogram estimator is authoritative: no floor found means no
    // floor visible (close-range/upper-body use), never a RANSAC plane on the body.
    if(g!=null){if(estimateFromGravity(g,xs,ys,zs,n))gravityMisses=0;else if(++gravityMisses>=3)valid=false;return;}
    float minVertical=cos(radians(g!=null?cfg.floorMaxTiltDeg:max(40,cfg.floorMaxTiltDeg)));
    int best=0;float bx=0,by=0,bz=0,bd=0;
    for(int it=0;it<140;it++){
      int a=random.nextInt(n),b=random.nextInt(n),c=random.nextInt(n);if(a==b||b==c||a==c)continue;
      float ux=xs[b]-xs[a],uy=ys[b]-ys[a],uz=zs[b]-zs[a],vx=xs[c]-xs[a],vy=ys[c]-ys[a],vz=zs[c]-zs[a];
      float cx=uy*vz-uz*vy,cy=uz*vx-ux*vz,cz=ux*vy-uy*vx,m=sqrt(cx*cx+cy*cy+cz*cz);if(m<1e-6f)continue;cx/=m;cy/=m;cz/=m;
      float vert=g!=null?abs(cx*g.x+cy*g.y+cz*g.z):abs(cy);if(vert<minVertical)continue;
      float dd=-(cx*xs[a]+cy*ys[a]+cz*zs[a]);if(dd<0){cx=-cx;cy=-cy;cz=-cz;dd=-dd;}
      // The camera is above the floor: normal points toward the camera (up) and the
      // plane lies below the optical centre (camera Y points down).
      if(cy>-0.35f||dd<0.20f||dd>2.8f)continue;
      int count=0;for(int i=0;i<n;i++){float tol=cfg.floorInlierM+0.004f*zs[i]*zs[i];if(abs(cx*xs[i]+cy*ys[i]+cz*zs[i]+dd)<=tol)count++;}
      if(count>best){best=count;bx=cx;by=cy;bz=cz;bd=dd;}
    }
    if(best<max(60,n*0.04f)){if(framesSinceEstimate==0&&!valid)return;return;}
    // Total-least-squares refit (normal and offset) on the inliers, twice with a
    // tightening band: three-point RANSAC normals are too noisy for joint heights.
    for(int pass=0;pass<2;pass++){
      double mx=0,my=0,mz=0;int k=0;float scale=pass==0?1.0f:.6f;
      for(int i=0;i<n;i++){float tol=(cfg.floorInlierM+0.004f*zs[i]*zs[i])*scale;if(abs(bx*xs[i]+by*ys[i]+bz*zs[i]+bd)<=tol){mx+=xs[i];my+=ys[i];mz+=zs[i];k++;}}
      if(k<30)break;mx/=k;my/=k;mz/=k;double[] C=new double[9];
      for(int i=0;i<n;i++){float tol=(cfg.floorInlierM+0.004f*zs[i]*zs[i])*scale;if(abs(bx*xs[i]+by*ys[i]+bz*zs[i]+bd)>tol)continue;double dx=xs[i]-mx,dy=ys[i]-my,dz=zs[i]-mz,wz=1.0/(zs[i]*zs[i]);
        C[0]+=wz*dx*dx;C[1]+=wz*dx*dy;C[2]+=wz*dx*dz;C[4]+=wz*dy*dy;C[5]+=wz*dy*dz;C[8]+=wz*dz*dz;}
      C[3]=C[1];C[6]=C[2];C[7]=C[5];double tr=C[0]+C[4]+C[8];
      // smallest eigenvector of C = dominant eigenvector of (tr*I - C)
      double qx=bx,qy=by,qz=bz;for(int it=0;it<40;it++){double rx=tr*qx-(C[0]*qx+C[1]*qy+C[2]*qz),ry=tr*qy-(C[3]*qx+C[4]*qy+C[5]*qz),rz=tr*qz-(C[6]*qx+C[7]*qy+C[8]*qz);
        double m=Math.sqrt(rx*rx+ry*ry+rz*rz);if(m<1e-12)break;qx=rx/m;qy=ry/m;qz=rz/m;}
      if(qx*bx+qy*by+qz*bz<0){qx=-qx;qy=-qy;qz=-qz;}
      // With a reliable accelerometer the floor normal IS gravity (to ~1 deg); a far
      // floor seen at grazing angles is much less accurate, so only the offset is fitted.
      if(g!=null){double sgn=(g.x*qx+g.y*qy+g.z*qz)<0?-1:1;qx=g.x*sgn;qy=g.y*sgn;qz=g.z*sgn;}
      bx=(float)qx;by=(float)qy;bz=(float)qz;bd=(float)-(qx*mx+qy*my+qz*mz);
    }
    if(valid){float dot=nx*bx+ny*by+nz*bz;if(dot>cos(radians(4))&&abs(d-bd)<0.05f){nx=lerp(nx,bx,.35f);ny=lerp(ny,by,.35f);nz=lerp(nz,bz,.35f);float m=sqrt(nx*nx+ny*ny+nz*nz);nx/=m;ny/=m;nz/=m;d=lerp(d,bd,.35f);inliers=best;return;}}
    nx=bx;ny=by;nz=bz;d=bd;inliers=best;valid=true;
  }
}
