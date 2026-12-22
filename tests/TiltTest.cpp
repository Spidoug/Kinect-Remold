#include <windows.h>
#include <cassert>
#include <iostream>
#include "Kinect360RemoldCameraKs.h"
#include "Kinect360RemoldSmartTilt.h"
int main(){
 namespace ks=Kinect360RemoldCameraControls;
 namespace st=remold::smart_tilt;
 KSPROPERTY_CAMERACONTROL_S q{};
 q.Property.Set=PROPSETID_VIDCAP_CAMERACONTROL;
 q.Property.Id=KSPROPERTY_CAMERACONTROL_TILT;
 q.Property.Flags=KSPROPERTY_TYPE_SET;
 ULONG count=0;
 auto set=[&](ULONG flags,LONG value){
  q.Flags=flags;q.Value=value;
  assert(ks::HandleKsProperty(&q.Property,sizeof q,nullptr,0,&count)==S_OK);
 };
 set(KSPROPERTY_CAMERACONTROL_FLAGS_MANUAL,4);
 assert(!ks::Global().autoTilt.load()&&ks::Global().tiltDegrees.load()==4);
 set(KSPROPERTY_CAMERACONTROL_FLAGS_AUTO,0);
 ks::SetStandardValue(KSPROPERTY_CAMERACONTROL_ZOOM,60);
 assert(ks::Global().faceTracking.load()&&ks::Global().autoTilt.load());
 q.Property.Flags=KSPROPERTY_TYPE_GET;
 KSPROPERTY_CAMERACONTROL_S result{};
 assert(ks::HandleKsProperty(&q.Property,sizeof q,&result,sizeof result,&count)==S_OK);
 assert(count==sizeof result && result.Flags==KSPROPERTY_CAMERACONTROL_FLAGS_AUTO);
 assert((result.Capabilities&KSPROPERTY_CAMERACONTROL_FLAGS_MANUAL)!=0);
 assert((result.Capabilities&KSPROPERTY_CAMERACONTROL_FLAGS_AUTO)!=0);
 st::Policy policy;
 for(int height:{480,720,1024}){
  for(int direction:{-1,0,1}){
   st::Controller control(policy);
   st::Motion m{};m.tickMs=1000;m.tiltValid=true;
   st::Face face{true,height/2+direction*height/4,height};
   auto action=control.Update(1000,m,face,{});
   if(direction==0)assert(!action.command);
   else assert(action.command && action.commandDegrees*direction<0);
   m.tiltValid=false;
   assert(!control.Update(1500,m,face,{}).command);
  }
 }
 std::cout<<"PASS KS manual/auto, zoom, face direction, centering and missing motor feedback"<<std::endl;
}
