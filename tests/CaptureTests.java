import java.util.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.*;
import java.nio.*;
import java.io.*;

public class CaptureTests extends SynKinectStudio {
  static void check(boolean ok,String message){if(!ok)throw new AssertionError(message);}
  public static void main(String[] args){
    try{new CaptureTests().exercise();System.exit(0);}
    catch(Throwable t){t.printStackTrace();System.exit(1);}
  }
  ScannerProtocol p;
  AtomicInteger live=new AtomicInteger(),peak=new AtomicInteger(),opens=new AtomicInteger();
  volatile Sensor sensor;
  class Sensor extends LocalTransport {
    BlockingQueue<Integer> packets=new LinkedBlockingQueue<>();
    int mask,current;
    boolean handshake=true,body;
    Sensor(){
      peak.accumulateAndGet(live.incrementAndGet(),Math::max);
      opens.incrementAndGet();
    }
    void write(byte[] req){mask=ByteBuffer.wrap(req).order(ByteOrder.LITTLE_ENDIAN).getInt(12);}
    void readFully(byte[] dest)throws IOException{
      ByteBuffer b=ByteBuffer.wrap(dest).order(ByteOrder.LITTLE_ENDIAN);
      if(handshake){
        handshake=false;
        b.putInt(p.MAGIC).putInt(p.VERSION).putInt(0).putInt(mask).putInt(640).putInt(480).putInt(p.REQUIRED_CAPABILITIES).putInt(1048576);
      }else if(body){b.putInt(current);body=false;}
      else{
        try{current=packets.take();}catch(InterruptedException e){throw new InterruptedIOException();}
        if(current<0)throw new EOFException("sensor lost");
        b.putInt(p.FRAME_MAGIC).putInt(p.VERSION).putInt(p.MODE_DEPTH).putInt(2).putInt(1)
          .putInt(p.DEPTH_FRAME_MM16).putInt(4).putInt(0).putLong(current);
        body=true;
      }
    }
    public void close(){if(!closed){closed=true;live.decrementAndGet();}}
  }
  byte[] command(int mask){
    return ByteBuffer.allocate(16).order(ByteOrder.LITTLE_ENDIAN).putInt(p.MAGIC).putInt(p.VERSION)
      .putInt(p.CMD_SUBSCRIBE_STREAMS).putInt(mask).array();
  }
  CaptureLease subscribe(CaptureRegistry registry,KinectDevice device,CapturePolicy cfg,int mask)throws Exception{
    CaptureLease reader=registry.lease(device,cfg);
    reader.write(command(mask));
    byte[] reply=new byte[p.REPLY_BYTES];reader.readFully(reply);
    check(ByteBuffer.wrap(reply).order(ByteOrder.LITTLE_ENDIAN).getInt(12)==mask,"negotiation");
    return reader;
  }
  int sequence(CaptureLease l)throws Exception{
    byte[] header=new byte[p.FRAME_HEADER_BYTES],payload=new byte[4];
    l.readFully(header);l.readFully(payload);
    int n=ByteBuffer.wrap(payload).order(ByteOrder.LITTLE_ENDIAN).getInt();
    check(ByteBuffer.wrap(header).order(ByteOrder.LITTLE_ENDIAN).getLong(32)==n,"torn packet");
    return n;
  }
  void exercise()throws Exception{
    studio=new StudioController(new StudioServices());p=studio.services.scannerProtocol;
    Properties values=new Properties();
    values.setProperty("capture.idleGraceMs","400");
    values.setProperty("capture.switchDebounceMs","10");
    values.setProperty("capture.retryBaseMs","20");
    values.setProperty("capture.retryLimit","3");
    values.setProperty("capture.retryMaxMs","50");
    values.setProperty("capture.cooldownMs","100");
    CapturePolicy cfg=new CapturePolicy(studio.services.configRules,values);
    CountDownLatch started=new CountDownLatch(1),resume=new CountDownLatch(1),done=new CountDownLatch(1);
    List<Long> delivered=new CopyOnWriteArrayList<>();
    AudioDelivery sink=new AudioDelivery((frame,scan)->{
      if(frame.frameNumber==1){
        started.countDown();
        try{resume.await();}catch(InterruptedException e){return;}
      }
      delivered.add(frame.frameNumber);
      if(frame.frameNumber==10)done.countDown();
    },2);
    for(int n=1;n<=10;n++){
      SpatialAudioFrame frame=new SpatialAudioFrame();frame.frameNumber=n;
      sink.onSpatialAudioFrame(frame,new SpatialAudioScanFrame());
      if(n==1)check(started.await(2,TimeUnit.SECONDS),"audio start");
    }
    resume.countDown();
    check(done.await(2,TimeUnit.SECONDS)&&sink.drops==7&&delivered.equals(List.of(1L,9L,10L)),"audio isolation");
    sink.cancel();sink.worker.join(2000);check(!sink.worker.isAlive(),"audio teardown");
    System.out.println("PASS audio bounded queue, order, cancellation");
    CaptureRecovery recovery=new CaptureRecovery(cfg);
    check(recovery.fail(0)==20&&recovery.fail(20)==40&&recovery.fail(60)==100&&recovery.circuitOpen,"breaker");
    recovery.sample(160);recovery.sample(160+cfg.stableMs);
    check(!recovery.circuitOpen&&recovery.fail(5000)==20,"stable recovery");
    KinectDevice d=new KinectDevice("test","xbox-360","1414","mock","Ready","","mock","","","","","depth,color",640,480,640,480,640,488,30,30);
    CaptureRegistry registry=new CaptureRegistry(p,endpoint->sensor=new Sensor());
    ExecutorService pool=Executors.newSingleThreadExecutor();
    Future<Void> test=pool.submit(()->{
      CaptureLease fast=subscribe(registry,d,cfg,p.STREAM_SESSION);
      CaptureLease slow=subscribe(registry,d,cfg,p.STREAM_DEPTH);
      check(opens.get()==1,"single owner");
      for(int i=1;i<=100;i++){
        sensor.packets.add(i);check(sequence(fast)==i,"fast reader");
      }
      check(sequence(slow)==101-cfg.capacity&&slow.drops==100-cfg.capacity,"drop oldest");
      sensor.packets.add(101);
      fast.readFully(new byte[p.FRAME_HEADER_BYTES]);
      check(ByteBuffer.wrap(fast.takeReadOnlyPayload(4)).order(ByteOrder.LITTLE_ENDIAN).getInt()==101,"shared wire payload");
      slow.close();fast.close();
      for(int i=0;i<100;i++)subscribe(registry,d,cfg,p.STREAM_SESSION).close();
      check(opens.get()==1,"warm reuse");
      CaptureLease depth=subscribe(registry,d,cfg,p.STREAM_DEPTH|p.STREAM_IR);
      check(opens.get()==2&&peak.get()==1,"serialized switch");
      sensor.packets.add(-1);
      try{sequence(depth);throw new AssertionError("missing failure");}catch(EOFException expected){}
      depth.close();
      CaptureLease recovered=subscribe(registry,d,cfg,p.STREAM_SESSION);
      sensor.packets.add(200);check(sequence(recovered)==200,"recovered");
      recovered.close();
      long deadline=captureClock()+cfg.graceMs+2000;
      while(live.get()!=0&&captureClock()<deadline)Thread.sleep(10);
      check(live.get()==0,"idle release");
      CaptureLease blocked=subscribe(registry,d,cfg,p.STREAM_SESSION);
      registry.timer.schedule(blocked::close,20,TimeUnit.MILLISECONDS);
      try{sequence(blocked);throw new AssertionError("cancel");}catch(EOFException expected){}
      return null;
    });
    try{test.get(15,TimeUnit.SECONDS);}
    finally{registry.dispose();pool.shutdownNow();}
    long end=captureClock()+2000;
    while(live.get()!=0&&captureClock()<end)Thread.sleep(10);
    check(live.get()==0&&peak.get()==1&&opens.get()==4,"handle balance");
    System.out.println("PASS capture fanout, overload, 100 warm switches, mode change, cancellation, loss, recovery and teardown. Peak="+peak+" live="+live);
  }
}
