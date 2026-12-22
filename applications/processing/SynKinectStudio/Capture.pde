// Wire-level fan-out. Only the device worker owns a physical video subscription.
// Lease consumers keep their existing parsers, calibrations and independent cursors.
interface VideoConnector { LocalTransport connect(String endpoint)throws IOException; }

class CapturePolicy {
  final int audioCapacity,settingsTimeoutMs;
  final int capacity,graceMs,debounceMs,baseMs,ceilingMs,attempts,cooldownMs,stableMs;
  CapturePolicy(ConfigRules rules,Properties p){
    audioCapacity=rules.integer(p,"capture.audioBlocks",8,1,64);
    settingsTimeoutMs=rules.integer(p,"capture.settingsTimeoutMs",250,10,5000);
    capacity=rules.integer(p,"capture.queueFrames",6,1,32);
    graceMs=rules.integer(p,"capture.idleGraceMs",650,0,10000);
    debounceMs=rules.integer(p,"capture.switchDebounceMs",90,0,2000);
    baseMs=rules.integer(p,"capture.retryBaseMs",250,10,10000);
    ceilingMs=rules.integer(p,"capture.retryMaxMs",4000,baseMs,60000);
    attempts=rules.integer(p,"capture.retryLimit",5,1,16);
    cooldownMs=rules.integer(p,"capture.cooldownMs",15000,ceilingMs,300000);
    stableMs=rules.integer(p,"capture.stableMs",2000,100,60000);
  }
}
class CaptureRecovery {
  final CapturePolicy policy;
  int failures;
  long until,first=-1;
  boolean circuitOpen;
  CaptureRecovery(CapturePolicy p){policy=p;}
  void sample(long now){
    if(failures==0)return;
    if(first<0)first=now;
    if(now-first>=policy.stableMs)reset();
  }
  void reset(){failures=0;until=0;first=-1;circuitOpen=false;}
  long fail(long now){
    first=-1;
    failures=Math.min(policy.attempts,failures+1);
    circuitOpen=failures>=policy.attempts;
    long delay=circuitOpen?policy.cooldownMs:Math.min(policy.ceilingMs,(long)policy.baseMs<<(failures-1));
    until=now+delay;
    return delay;
  }
}
long captureClock(){return System.nanoTime()/1000000L;}
class CapturePacket {
  final byte[] header,body;
  final int stream;
  CapturePacket(byte[] h,byte[] b,int stream){header=h;body=b;this.stream=stream;}
}
class CaptureRegistry {
  final VideoConnector connector;
  final ScannerProtocol protocol;
  final Map<String,CaptureSlot> slots=new HashMap<String,CaptureSlot>();
  final java.util.concurrent.ScheduledThreadPoolExecutor timer;
  volatile boolean disposed;
  CaptureRegistry(ScannerProtocol p,VideoConnector c){
    protocol=p;connector=c;
    timer=new java.util.concurrent.ScheduledThreadPoolExecutor(1,r->{
      Thread t=new Thread(r,"Studio-Capture-Control");t.setDaemon(true);return t;
    });
    timer.setRemoveOnCancelPolicy(true);
  }
  synchronized CaptureLease lease(KinectDevice d,CapturePolicy policy)throws IOException{
    if(disposed)throw new IOException("capture disposed");
    String key=d.registryKey();
    CaptureSlot slot=slots.get(key);
    if(slot==null){slot=new CaptureSlot(this,policy);slots.put(key,slot);}
    return new CaptureLease(slot,d.endpoint);
  }
  synchronized void dispose(){
    disposed=true;
    for(CaptureSlot s:slots.values())s.shutdown();
    slots.clear();timer.shutdownNow();
  }
}
class CaptureSlot {
  final CaptureRegistry registry;
  final CapturePolicy policy;
  final CaptureRecovery retry;
  final ArrayList<CaptureLease> readers=new ArrayList<CaptureLease>();
  java.util.concurrent.ScheduledFuture<?> idle;
  Thread worker;

  String endpoint;
  byte[] request,reply,extension;
  int mask;
  volatile long errors,switches;
  long opens,lastRelease;
  boolean retiring;
  CaptureSlot(CaptureRegistry r,CapturePolicy p){registry=r;policy=p;retry=new CaptureRecovery(p);}
  boolean compatible(CaptureLease l){
    if(!l.endpoint.equals(endpoint)||request.length!=l.request.length)return false;
    // A depth reader can consume a subset. HQ and non-HQ colour need distinct negotiations.
    return Arrays.equals(request,l.request)||
      (l.mask==registry.protocol.STREAM_DEPTH&&(mask&l.mask)!=0&&request.length==16);
  }
  synchronized void attach(CaptureLease l)throws IOException{
    for(;;){
      if(l.closed||registry.disposed||Thread.currentThread().isInterrupted())throw new EOFException("capture cancelled");
      long now=captureClock();
      if(worker!=null&&!retiring&&compatible(l)){
        cancelIdle();readers.add(l);
        if(reply!=null)l.ready(reply,extension);
        return;
      }
      long delay=retry.until-now;
      if(worker!=null){
        if(!retiring&&!readers.isEmpty())throw new IOException("capture incompatible with active session");
        delay=retiring?0:lastRelease+policy.debounceMs-now;
        if(!retiring&&delay<=0){switches++;retire();delay=0;}
      }else if(delay<=0){
        if(lastRelease>0&&mask!=l.mask)l.switchMs=now-l.start;
        endpoint=l.endpoint;mask=l.mask;request=l.request;
        readers.add(l);
        worker=new Thread(this::pump,"Studio-Capture-"+(++opens));
        worker.setDaemon(true);worker.start();return;
      }
      try{wait(Math.max(0L,delay));}
      catch(InterruptedException e){Thread.currentThread().interrupt();throw new InterruptedIOException("capture cancelled");}
    }
  }
  void cancelIdle(){if(idle!=null){idle.cancel(false);idle=null;}}
  synchronized void detach(CaptureLease l){
    if(readers.remove(l)&&readers.isEmpty()&&worker!=null&&!retiring&&!registry.disposed){
      lastRelease=captureClock();
      idle=registry.timer.schedule(()->{
        synchronized(CaptureSlot.this){if(readers.isEmpty()&&worker!=null&&!retiring)retire();}
      },policy.graceMs,TimeUnit.MILLISECONDS);
    }
    notifyAll();
  }
  void retire(){
    retiring=true;cancelIdle();
    worker.interrupt();
  }
  synchronized void shutdown(){
    cancelIdle();
    if(worker!=null)retire();
    for(CaptureLease l:readers)l.fail("capture disposed");
    readers.clear();notifyAll();
  }
  void pump(){
    ScannerProtocol p=registry.protocol;
    String reason="capture stopped";
    try(LocalTransport pipe=registry.connector.connect(endpoint)){
      synchronized(this){if(retiring)return;}
      pipe.write(request);
      byte[] response=new byte[p.REPLY_BYTES];pipe.readFully(response);
      ByteBuffer b=ByteBuffer.wrap(response).order(ByteOrder.LITTLE_ENDIAN);
      int max=b.getInt(28);
      if(b.getInt(0)!=p.MAGIC||b.getInt(4)!=p.VERSION||b.getInt(8)<0||b.getInt(12)!=mask||
         max<=0||max>p.ABSOLUTE_MAX_PAYLOAD_BYTES)throw new IOException("capture subscription rejected");
      byte[] extra=null;
      if(request.length>16&&(request[request.length-1]&255)==p.REPLY_EXTENSION_REQUEST&&
         b.getInt(32)==p.DEPTH_CALIBRATION_NATIVE_EXTENDED){
        extra=new byte[p.REPLY_EXTENSION_BYTES];pipe.readFully(extra);
      }
      synchronized(this){
        if(retiring)return;
        reply=response;extension=extra;
        for(CaptureLease l:readers)l.ready(reply,extension);
      }
      while(!Thread.currentThread().isInterrupted()){
        byte[] header=new byte[p.FRAME_HEADER_BYTES];pipe.readFully(header);
        ByteBuffer h=ByteBuffer.wrap(header).order(ByteOrder.LITTLE_ENDIAN);
        int stream=scannerMaskForMode(h.getInt(8)),size=h.getInt(24);
        if(h.getInt(0)!=p.FRAME_MAGIC||h.getInt(4)!=p.VERSION||(stream&mask)==0||size<=0||size>max)
          throw new IOException("capture frame rejected");
        byte[] body=new byte[size];pipe.readFully(body);
        CapturePacket packet=new CapturePacket(header,body,stream);
        synchronized(this){
          if(retiring)return;
          retry.sample(captureClock());
          for(CaptureLease l:readers)if((l.mask&stream)!=0)l.offer(packet);
        }
      }
    }catch(Exception e){reason=safeStudioMessage(e);}
    finally{
      synchronized(this){
        cancelIdle();
        if(!retiring&&!registry.disposed){
          errors++;retry.fail(captureClock());
          println("event=capture_failure instance="+hashCode()+" failures="+retry.failures+" circuit="+retry.circuitOpen+" retry_at_ms="+retry.until);
        }
        for(CaptureLease l:readers)l.fail(reason);
        readers.clear();worker=null;reply=extension=request=null;retiring=false;notifyAll();
      }
    }
  }
}
class CaptureLease extends LocalTransport {
  final CaptureSlot slot;
  final String endpoint;
  final long start=captureClock();
  long switchMs=-1;
  final ArrayDeque<CapturePacket> queue=new ArrayDeque<CapturePacket>();
  byte[] request,reply,extension,payload;
  int mask;
  long first=-1,last,frames,drops;
  String failure;
  CaptureLease(CaptureSlot slot,String endpoint){this.slot=slot;this.endpoint=endpoint;}
  void write(byte[] command)throws IOException{
    if(request!=null||command.length<16)throw new IOException("invalid subscription");
    request=command.clone();mask=ByteBuffer.wrap(request).order(ByteOrder.LITTLE_ENDIAN).getInt(12);
    slot.attach(this);
  }
  synchronized void ready(byte[] response,byte[] extra){
    if(closed)return;
    reply=response.clone();ByteBuffer.wrap(reply).order(ByteOrder.LITTLE_ENDIAN).putInt(12,mask);
    extension=extra;notifyAll();
  }
  synchronized void offer(CapturePacket packet){
    if(closed)return;
    if(queue.size()==slot.policy.capacity){queue.removeFirst();drops++;}
    queue.addLast(packet);notifyAll();
  }
  synchronized void fail(String reason){failure=reason==null?"capture failed":reason;notifyAll();}
  // Valid only immediately after a header. The wire packet is immutable once published.
  synchronized byte[] takeReadOnlyPayload(int expected)throws IOException{
    if(closed||failure!=null)throw new EOFException(closed?"capture cancelled":failure);
    if(payload==null||payload.length!=expected)throw new IOException("capture payload size");
    byte[] result=payload;
    payload=null;
    return result;
  }
  synchronized boolean transportFailed(){return failure!=null;}
  void readFully(byte[] dest)throws IOException{
    byte[] data;
    synchronized(this){
      while(!closed&&failure==null&&reply==null&&extension==null&&payload==null&&queue.isEmpty()){
        try{wait();}catch(InterruptedException e){Thread.currentThread().interrupt();throw new InterruptedIOException("capture cancelled");}
      }
      if(closed||failure!=null)throw new EOFException(closed?"capture cancelled":failure);
      if(reply!=null){data=reply;reply=null;}
      else if(extension!=null){data=extension;extension=null;}
      else if(payload!=null){data=payload;payload=null;}
      else{
        CapturePacket packet=queue.removeFirst();data=packet.header;payload=packet.body;
        last=captureClock();if(frames++==0)first=last;
      }
    }
    if(dest.length!=data.length)throw new IOException("capture packet size");
    System.arraycopy(data,0,dest,0,data.length);
  }
  public void close(){
    synchronized(this){if(closed)return;closed=true;queue.clear();payload=reply=extension=null;notifyAll();}
    slot.detach(this);
    double fps=frames>1&&last>first?(frames-1)*1000.0/(last-first):0;
    println("event=capture_release instance="+hashCode()+" source="+slot.hashCode()+" mask="+mask+
      " switch_ms="+switchMs+" first_ms="+(first<0?-1:first-start)+" fps="+fps+" frames="+frames+" drops="+drops+
      " reconnects="+slot.errors+" switches="+slot.switches);
  }
}
