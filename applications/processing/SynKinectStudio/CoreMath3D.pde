// ===== SynKinect Studio / Core (shared by all modules) / Math3D.pde =====
class RigidTransform {
  float[] m = new float[16];

  RigidTransform() { setIdentity(); }

  void setIdentity() {
    Arrays.fill(m, 0);
    m[0] = m[5] = m[10] = m[15] = 1;
  }

  void set(RigidTransform o) { arrayCopy(o.m, m); }

  PVector apply(PVector p) {
    return new PVector(
      m[0]*p.x + m[1]*p.y + m[2]*p.z + m[3],
      m[4]*p.x + m[5]*p.y + m[6]*p.z + m[7],
      m[8]*p.x + m[9]*p.y + m[10]*p.z + m[11]
    );
  }

  PVector rotate(PVector p) {
    return new PVector(
      m[0]*p.x + m[1]*p.y + m[2]*p.z,
      m[4]*p.x + m[5]*p.y + m[6]*p.z,
      m[8]*p.x + m[9]*p.y + m[10]*p.z
    );
  }

  RigidTransform multiply(RigidTransform b) {
    RigidTransform r = new RigidTransform();
    for (int row = 0; row < 4; row++) {
      for (int col = 0; col < 4; col++) {
        float s = 0;
        for (int k = 0; k < 4; k++) s += m[row*4+k] * b.m[k*4+col];
        r.m[row*4+col] = s;
      }
    }
    return r;
  }

  RigidTransform inverseRigid() {
    RigidTransform r=new RigidTransform();
    r.m[0]=m[0];r.m[1]=m[4];r.m[2]=m[8];
    r.m[4]=m[1];r.m[5]=m[5];r.m[6]=m[9];
    r.m[8]=m[2];r.m[9]=m[6];r.m[10]=m[10];
    r.m[3]=-(r.m[0]*m[3]+r.m[1]*m[7]+r.m[2]*m[11]);
    r.m[7]=-(r.m[4]*m[3]+r.m[5]*m[7]+r.m[6]*m[11]);
    r.m[11]=-(r.m[8]*m[3]+r.m[9]*m[7]+r.m[10]*m[11]);
    return r;
  }

  RigidTransform fromRotationTranslation(float[][] R, PVector t) {
    RigidTransform x = new RigidTransform();
    x.m[0]=R[0][0]; x.m[1]=R[0][1]; x.m[2]=R[0][2]; x.m[3]=t.x;
    x.m[4]=R[1][0]; x.m[5]=R[1][1]; x.m[6]=R[1][2]; x.m[7]=t.y;
    x.m[8]=R[2][0]; x.m[9]=R[2][1]; x.m[10]=R[2][2]; x.m[11]=t.z;
    return x;
  }
}

class QuaternionFit {
  RigidTransform fit(ArrayList<PVector> src, ArrayList<PVector> dst) {
    return fitWeighted(src,dst,null);
  }

  // Symmetric Jacobi diagonalization of Horn's matrix. Choose the largest
  // algebraic eigenvalue, including for planar clouds and half turns.
  double[] rotationQuaternion(double[][] a){
    double[][] v=new double[4][4];
    double scale=0;
    for(int i=0;i<4;i++){
      v[i][i]=1;
      for(double x:a[i])scale=Math.max(scale,Math.abs(x));
    }
    for(int iter=0;iter<64;iter++){
      int p=0,q=1;
      for(int i=0;i<4;i++)for(int j=i+1;j<4;j++)
        if(Math.abs(a[i][j])>Math.abs(a[p][q])){p=i;q=j;}
      if(Math.abs(a[p][q])<=scale*1e-13)break;
      double angle=.5*Math.atan2(2*a[p][q],a[q][q]-a[p][p]);
      double c=Math.cos(angle),s=Math.sin(angle);
      double pp=a[p][p],qq=a[q][q],pq=a[p][q];
      for(int k=0;k<4;k++){
        if(k!=p&&k!=q){
          double x=a[k][p],y=a[k][q];
          a[p][k]=a[k][p]=c*x-s*y;
          a[q][k]=a[k][q]=s*x+c*y;
        }
        double x=v[k][p],y=v[k][q];
        v[k][p]=c*x-s*y;
        v[k][q]=s*x+c*y;
      }
      a[p][p]=c*c*pp+s*s*qq-2*c*s*pq;
      a[q][q]=s*s*pp+c*c*qq+2*c*s*pq;
      a[p][q]=a[q][p]=0;
    }
    int best=0;
    for(int i=1;i<4;i++)if(a[i][i]>a[best][best])best=i;
    return new double[]{v[0][best],v[1][best],v[2][best],v[3][best]};
  }

  double pointWeight(ArrayList<Float> weights,int index){
    if(weights==null)return 1;
    Float weight=weights.get(index);
    return weight!=null && Float.isFinite(weight) && weight>0 ? weight : 0;
  }

  RigidTransform fitWeighted(ArrayList<PVector> src,ArrayList<PVector> dst,ArrayList<Float> weights){
    int n=min(src.size(),dst.size());
    if(weights!=null)n=min(n,weights.size());

    int used=0;
    double total=0,sx=0,sy=0,sz=0,dx=0,dy=0,dz=0;
    for(int i=0;i<n;i++){
      double weight=pointWeight(weights,i);
      if(weight==0)continue;
      PVector a=src.get(i),b=dst.get(i);
      used++;
      total+=weight;
      sx+=weight*a.x; sy+=weight*a.y; sz+=weight*a.z;
      dx+=weight*b.x; dy+=weight*b.y; dz+=weight*b.z;
    }
    if(used<3)return new RigidTransform();
    sx/=total; sy/=total; sz/=total;
    dx/=total; dy/=total; dz/=total;

    double xx=0,xy=0,xz=0,yx=0,yy=0,yz=0,zx=0,zy=0,zz=0;
    for(int i=0;i<n;i++){
      double weight=pointWeight(weights,i);
      if(weight==0)continue;
      PVector a=src.get(i),b=dst.get(i);
      double ax=weight*(a.x-sx),ay=weight*(a.y-sy),az=weight*(a.z-sz);
      double bx=b.x-dx,by=b.y-dy,bz=b.z-dz;
      xx+=ax*bx; xy+=ax*by; xz+=ax*bz;
      yx+=ay*bx; yy+=ay*by; yz+=ay*bz;
      zx+=az*bx; zy+=az*by; zz+=az*bz;
    }

    double[] q=rotationQuaternion(new double[][]{
      {xx+yy+zz, yz-zy,    zx-xz,    xy-yx},
      {yz-zy,    xx-yy-zz, xy+yx,    zx+xz},
      {zx-xz,    xy+yx,    yy-xx-zz, yz+zy},
      {xy-yx,    zx+xz,    yz+zy,    zz-xx-yy}
    });
    double w=q[0],x=q[1],y=q[2],z=q[3];
    RigidTransform out=new RigidTransform();
    float[] m=out.m;
    m[0]=(float)(1-2*(y*y+z*z)); m[1]=(float)(2*(x*y-z*w)); m[2]=(float)(2*(x*z+y*w));
    m[4]=(float)(2*(x*y+z*w)); m[5]=(float)(1-2*(x*x+z*z)); m[6]=(float)(2*(y*z-x*w));
    m[8]=(float)(2*(x*z-y*w)); m[9]=(float)(2*(y*z+x*w)); m[10]=(float)(1-2*(x*x+y*y));
    m[3]=(float)(dx-m[0]*sx-m[1]*sy-m[2]*sz);
    m[7]=(float)(dy-m[4]*sx-m[5]*sy-m[6]*sz);
    m[11]=(float)(dz-m[8]*sx-m[9]*sy-m[10]*sz);
    return out;
  }
}
