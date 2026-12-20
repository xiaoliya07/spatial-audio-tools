"""Estimate and apply an FIR whitening predictor on synthesized IGF lines."""
import numpy as np


def shape(patch):
    order = min(8,len(patch)//4)
    if order==0:
        return patch
    lags = np.arange(order+1)
    ac = np.zeros(order+1)
    # Normalize the thirds separately so a loud subband cannot dominate.
    for section in np.split(patch,[len(patch)//3,2*len(patch)//3]):
        x = section.astype(float)
        energy = x@x
        if energy<=3.7e-9:
            return patch
        for lag in range(min(order+1,len(x))):
            ac[lag] += (x[lag:] @ x[:len(x)-lag])/energy
    ac *= np.round(1-(3*lags/64)**2,6)
    # Step up the prediction polynomial, limiting reflection at each order.
    coeff = np.ones(1)
    error = ac[0]
    for k in range(1,order+1):
        if error<1.52e-5:
            break
        reflection = np.clip(-(coeff @ ac[k:0:-1])/error,-.999,.999)
        coeff = np.append(coeff,0)+reflection*np.insert(coeff[::-1],0,0)
        error *= 1-reflection**2
    return np.convolve(patch,coeff[:8])[:len(patch)]
