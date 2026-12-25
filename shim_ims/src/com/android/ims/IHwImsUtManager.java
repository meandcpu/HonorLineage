package com.android.ims;

import android.os.Binder;
import android.os.IBinder;
import android.os.IInterface;

public interface IHwImsUtManager extends IInterface {
    abstract class Stub extends Binder implements IHwImsUtManager {
        public Stub() {
            attachInterface(this, "com.android.ims.IHwImsUtManager");
        }
        @Override
        public IBinder asBinder() {
            return this;
        }
    }
}
