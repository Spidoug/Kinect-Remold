#include "../drivers/modules/kinect-xbox-360-remold/windows/source/components/camera/source/bridge/IsoSchedule.h"
#include <cassert>
#include <cstdio>
int main(){
    IsoSchedule<8> queue;
    for(unsigned i=0;i<10000;++i){
        auto slot=queue.take();
        assert(slot==i%8);
        if(slot==0){assert(queue.retry());}
        else queue.completed();
    }
    for(unsigned i=1;i<16;++i){assert(queue.retry());}
    assert(!queue.retry());
    queue.completed();
    assert(queue.retry());
    std::puts("PASS ordered ISO ring, repeated slot zero failures and bounded retry");
}
