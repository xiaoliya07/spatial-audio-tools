#include <stdio.h>
extern int impeghd_hoa_ren_block_process(void*,float*,int,unsigned,int,void*,float*);
int observe(void* handle,float* data,int count,unsigned frames,int protect,void* scratch,float* out) {
    FILE* file=fopen("field.raw","ab");
    if(!file) return -1;
    fwrite(data,sizeof(float),count*frames,file);
    fclose(file);
    return impeghd_hoa_ren_block_process(handle,data,count,frames,protect,scratch,out);
}
