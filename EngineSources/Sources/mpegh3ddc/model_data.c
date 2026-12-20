/* Build adapter: export USAC probability and filter data from the linked ROM.
   The resulting local file is subject to Vendor/libmpegh/LICENSE and LICENSE2. */
#include <stdint.h>
#include <stdio.h>

extern const uint32_t ia_core_coder_ari_hash_m[742];
extern const uint16_t ia_core_coder_ari_lookup_m[742];
extern const uint8_t ia_core_coder_ari_hash_m_1[742];
extern const uint16_t ia_core_coder_ari_cf_m[64][17];
extern const uint16_t ia_core_coder_ari_cf_r[3][4];

#define EMIT(array) if (fwrite(array, sizeof(array), 1, stdout) != 1) return 1
extern const float ia_ltpf_filter_coef1[2][8];
extern const float ia_ltpf_filter_coef2[4][7];

extern const uint16_t ia_core_coder_fdp_s1[129];
extern const int16_t ia_core_coder_fdp_s2[129];

extern const float *const ia_core_coder_mdst_fcoeff_longshort_curr[2][2];
extern const float *const ia_core_coder_mdst_fcoeff_start_curr[2][2];
extern const float *const ia_core_coder_mdst_fcoeff_stop_cur[2][2];
extern const float *const ia_core_coder_mdst_fcoeff_stopstart_cur[2][2];
extern const float *const ia_core_coder_mdst_fcoeff_l_s_start_left_prev[2];
extern const float *const ia_core_coder_mdst_fcoeff_stop_stopstart_left_prev[2];

static int export_mdst(void) {
    const float *const (*sets[])[2] = {
        ia_core_coder_mdst_fcoeff_longshort_curr, ia_core_coder_mdst_fcoeff_start_curr,
        ia_core_coder_mdst_fcoeff_stop_cur, ia_core_coder_mdst_fcoeff_stopstart_cur
    };
    for (int k=0; k<4; k++)
        for (int i=0; i<2; i++)
            for (int j=0; j<2; j++)
                if (fwrite(sets[k][i][j], sizeof(float), 7, stdout)!=7) return 1;
    for (int i=0; i<2; i++) {
        if (fwrite(ia_core_coder_mdst_fcoeff_l_s_start_left_prev[i],sizeof(float),7,stdout)!=7 ||
            fwrite(ia_core_coder_mdst_fcoeff_stop_stopstart_left_prev[i],sizeof(float),7,stdout)!=7)
            return 1;
    }
    return fflush(stdout)!=0;
}

extern const uint16_t ia_core_coder_cf_se_01[27];
extern const uint16_t ia_core_coder_cf_se_10[27];
extern const uint16_t ia_core_coder_cf_se_02[7][27];
extern const uint16_t ia_core_coder_cf_se_20[7][27];
extern const uint16_t ia_core_coder_cf_se_11[7][7][27];
extern const int16_t ia_core_coder_cf_offset_se_02[7];
extern const int16_t ia_core_coder_cf_offset_se_20[7];
extern const int16_t ia_core_coder_cf_offset_se_11[7][7];

extern const float *ia_hoa_azimuths[6], *ia_hoa_cos_inclinations[6];
extern const float ia_hoa_inv_dyn_win_pow_table[7][1024];

extern const float *ia_hoa_search_grid_azimuths[3], *ia_hoa_cos_search_grid_inclinations[3];

int main(int argc, char **argv) {
    if (argc == 2 && argv[1][0] == 'd') {
        if (fwrite(ia_hoa_search_grid_azimuths[2],sizeof(float),900,stdout)!=900 ||
            fwrite(ia_hoa_cos_search_grid_inclinations[2],sizeof(float),900,stdout)!=900) return 1;
        return fflush(stdout) != 0;
    }
    if (argc == 2 && argv[1][0] == 'h') {
        for (int i=0; i<6; i++) {
            size_t n=(i+2)*(i+2);
            if (fwrite(ia_hoa_azimuths[i],sizeof(float),n,stdout)!=n ||
                fwrite(ia_hoa_cos_inclinations[i],sizeof(float),n,stdout)!=n) return 1;
        }
        EMIT(ia_hoa_inv_dyn_win_pow_table[0]);
        return fflush(stdout) != 0;
    }
    if (argc == 2 && argv[1][0] == 'i') {
        EMIT(ia_core_coder_cf_se_01);
        EMIT(ia_core_coder_cf_se_10);
        EMIT(ia_core_coder_cf_se_02);
        EMIT(ia_core_coder_cf_se_20);
        EMIT(ia_core_coder_cf_se_11);
        EMIT(ia_core_coder_cf_offset_se_02);
        EMIT(ia_core_coder_cf_offset_se_20);
        EMIT(ia_core_coder_cf_offset_se_11);
        return fflush(stdout) != 0;
    }
    if (argc == 2 && argv[1][0] == 'm') return export_mdst();
    if (argc == 2 && argv[1][0] == 'p') {
        EMIT(ia_core_coder_fdp_s1);
        EMIT(ia_core_coder_fdp_s2);
        return fflush(stdout) != 0;
    }
    if (argc == 2 && argv[1][0] == 'f') {
        EMIT(ia_ltpf_filter_coef1);
        EMIT(ia_ltpf_filter_coef2);
        return fflush(stdout) != 0;
    }
    EMIT(ia_core_coder_ari_hash_m);
    EMIT(ia_core_coder_ari_lookup_m);
    EMIT(ia_core_coder_ari_hash_m_1);
    EMIT(ia_core_coder_ari_cf_m);
    EMIT(ia_core_coder_ari_cf_r);
    return fflush(stdout) != 0;
}
