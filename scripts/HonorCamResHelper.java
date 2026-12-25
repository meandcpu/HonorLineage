package com.hihonor.honorlineage;

import android.content.res.AssetManager;
import android.content.res.Resources;
import java.lang.reflect.InvocationHandler;
import java.lang.reflect.Method;
import java.lang.reflect.Proxy;
import java.util.Collections;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;

public final class HonorCamResHelper {
    private static volatile boolean sInited;
    private static final ConcurrentHashMap<Class<?>, Object> sProxies = new ConcurrentHashMap<>();

    private static final InvocationHandler NOOP_HANDLER = new InvocationHandler() {
        @Override
        public Object invoke(Object proxy, Method method, Object[] args) {
            String name = method.getName();
            if ("toString".equals(name) && (args == null || args.length == 0)) {
                return "HonorNoOpProxy";
            }
            if ("hashCode".equals(name) && (args == null || args.length == 0)) {
                return System.identityHashCode(proxy);
            }
            if ("equals".equals(name) && args != null && args.length == 1) {
                return proxy == args[0];
            }
            Class<?> ret = method.getReturnType();
            if (ret == boolean.class) return Boolean.FALSE;
            if (ret == int.class) return 0;
            if (ret == long.class) return 0L;
            if (ret == float.class) return 0.0f;
            if (ret == double.class) return 0.0d;
            if (ret == short.class) return (short) 0;
            if (ret == byte.class) return (byte) 0;
            if (ret == char.class) return '\0';
            if (ret == List.class) return Collections.emptyList();
            if (ret == Map.class) return Collections.emptyMap();
            if (ret == Set.class) return Collections.emptySet();
            return null;
        }
    };

    public static Resources getSystemResources() {
        Resources r = Resources.getSystem();
        if (!sInited && r != null) {
            synchronized (HonorCamResHelper.class) {
                if (!sInited) {
                    sInited = true;
                    try {
                        AssetManager am = r.getAssets();
                        if (am != null) {
                            AssetManager.class
                                    .getMethod("addAssetPath", String.class)
                                    .invoke(am, "/system_ext/framework/framework-res-hnext.apk");
                        }
                    } catch (Throwable ignored) {
                    }
                }
            }
        }
        return r;
    }

    public static Object getNoOpProxy(Class<?> iface) {
        if (iface == null || !iface.isInterface()) {
            return null;
        }
        Object cached = sProxies.get(iface);
        if (cached != null) {
            return cached;
        }
        try {
            Object p = Proxy.newProxyInstance(iface.getClassLoader(), new Class<?>[] { iface }, NOOP_HANDLER);
            sProxies.putIfAbsent(iface, p);
            return sProxies.get(iface);
        } catch (Throwable ignored) {
            return null;
        }
    }
}
