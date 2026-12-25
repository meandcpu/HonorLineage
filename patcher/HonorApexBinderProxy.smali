.class public final Lcom/android/server/pm/HonorApexBinderProxy;
.super Ljava/lang/Object;
.source "HonorApexBinderProxy.java"

# interfaces
.implements Landroid/os/IBinder;


# instance fields
.field private final mRemote:Landroid/os/IBinder;


# direct methods
.method public constructor <init>(Landroid/os/IBinder;)V
    .locals 0

    invoke-direct {p0}, Ljava/lang/Object;-><init>()V

    iput-object p1, p0, Lcom/android/server/pm/HonorApexBinderProxy;->mRemote:Landroid/os/IBinder;

    return-void
.end method

.method public static wrap(Landroid/os/IBinder;)Landroid/os/IBinder;
    .locals 1

    if-nez p0, :cond_0

    const/4 v0, 0x0

    return-object v0

    :cond_0
    new-instance v0, Lcom/android/server/pm/HonorApexBinderProxy;

    invoke-direct {v0, p0}, Lcom/android/server/pm/HonorApexBinderProxy;-><init>(Landroid/os/IBinder;)V

    return-object v0
.end method


# virtual methods
.method public dump(Ljava/io/FileDescriptor;[Ljava/lang/String;)V
    .locals 1
    .annotation system Ldalvik/annotation/Throws;
        value = {
            Landroid/os/RemoteException;
        }
    .end annotation

    iget-object v0, p0, Lcom/android/server/pm/HonorApexBinderProxy;->mRemote:Landroid/os/IBinder;

    invoke-interface {v0, p1, p2}, Landroid/os/IBinder;->dump(Ljava/io/FileDescriptor;[Ljava/lang/String;)V

    return-void
.end method

.method public dumpAsync(Ljava/io/FileDescriptor;[Ljava/lang/String;)V
    .locals 1
    .annotation system Ldalvik/annotation/Throws;
        value = {
            Landroid/os/RemoteException;
        }
    .end annotation

    iget-object v0, p0, Lcom/android/server/pm/HonorApexBinderProxy;->mRemote:Landroid/os/IBinder;

    invoke-interface {v0, p1, p2}, Landroid/os/IBinder;->dumpAsync(Ljava/io/FileDescriptor;[Ljava/lang/String;)V

    return-void
.end method

.method public getExtension()Landroid/os/IBinder;
    .locals 1
    .annotation system Ldalvik/annotation/Throws;
        value = {
            Landroid/os/RemoteException;
        }
    .end annotation

    iget-object v0, p0, Lcom/android/server/pm/HonorApexBinderProxy;->mRemote:Landroid/os/IBinder;

    invoke-interface {v0}, Landroid/os/IBinder;->getExtension()Landroid/os/IBinder;

    move-result-object v0

    return-object v0
.end method

.method public getInterfaceDescriptor()Ljava/lang/String;
    .locals 1
    .annotation system Ldalvik/annotation/Throws;
        value = {
            Landroid/os/RemoteException;
        }
    .end annotation

    iget-object v0, p0, Lcom/android/server/pm/HonorApexBinderProxy;->mRemote:Landroid/os/IBinder;

    invoke-interface {v0}, Landroid/os/IBinder;->getInterfaceDescriptor()Ljava/lang/String;

    move-result-object v0

    return-object v0
.end method

.method public isBinderAlive()Z
    .locals 1

    iget-object v0, p0, Lcom/android/server/pm/HonorApexBinderProxy;->mRemote:Landroid/os/IBinder;

    invoke-interface {v0}, Landroid/os/IBinder;->isBinderAlive()Z

    move-result v0

    return v0
.end method

.method public linkToDeath(Landroid/os/IBinder$DeathRecipient;I)V
    .locals 1
    .annotation system Ldalvik/annotation/Throws;
        value = {
            Landroid/os/RemoteException;
        }
    .end annotation

    iget-object v0, p0, Lcom/android/server/pm/HonorApexBinderProxy;->mRemote:Landroid/os/IBinder;

    invoke-interface {v0, p1, p2}, Landroid/os/IBinder;->linkToDeath(Landroid/os/IBinder$DeathRecipient;I)V

    return-void
.end method

.method public pingBinder()Z
    .locals 1

    iget-object v0, p0, Lcom/android/server/pm/HonorApexBinderProxy;->mRemote:Landroid/os/IBinder;

    invoke-interface {v0}, Landroid/os/IBinder;->pingBinder()Z

    move-result v0

    return v0
.end method

.method public queryLocalInterface(Ljava/lang/String;)Landroid/os/IInterface;
    .locals 1

    const/4 v0, 0x0

    return-object v0
.end method

.method public shellCommand(Ljava/io/FileDescriptor;Ljava/io/FileDescriptor;Ljava/io/FileDescriptor;[Ljava/lang/String;Landroid/os/ShellCallback;Landroid/os/ResultReceiver;)V
    .locals 7
    .annotation system Ldalvik/annotation/Throws;
        value = {
            Landroid/os/RemoteException;
        }
    .end annotation

    iget-object v0, p0, Lcom/android/server/pm/HonorApexBinderProxy;->mRemote:Landroid/os/IBinder;

    move-object v1, p1

    move-object v2, p2

    move-object v3, p3

    move-object v4, p4

    move-object v5, p5

    move-object v6, p6

    invoke-interface/range {v0 .. v6}, Landroid/os/IBinder;->shellCommand(Ljava/io/FileDescriptor;Ljava/io/FileDescriptor;Ljava/io/FileDescriptor;[Ljava/lang/String;Landroid/os/ShellCallback;Landroid/os/ResultReceiver;)V

    return-void
.end method

.method public transact(ILandroid/os/Parcel;Landroid/os/Parcel;I)Z
    .locals 2
    .annotation system Ldalvik/annotation/Throws;
        value = {
            Landroid/os/RemoteException;
        }
    .end annotation

    const/4 v0, 0x4

    if-ne p1, v0, :cond_5

    const/4 p1, 0x5

    goto :goto_forward

    :cond_5
    const/4 v0, 0x5

    if-ne p1, v0, :cond_6

    const/4 p1, 0x6

    goto :goto_forward

    :cond_6
    const/4 v0, 0x6

    if-ne p1, v0, :cond_7

    const/4 p1, 0x7

    goto :goto_forward

    :cond_7
    const/4 v0, 0x7

    if-ne p1, v0, :cond_8

    const/16 p1, 0x8

    goto :goto_forward

    :cond_8
    const/16 v0, 0x8

    if-ne p1, v0, :cond_21

    const/16 p1, 0x9

    goto :goto_forward

    :cond_21
    const/16 v0, 0x15

    if-ne p1, v0, :cond_proto

    const/16 p1, 0x18

    goto :goto_forward

    :cond_proto
    const v0, 0x5f000000

    if-lt p1, v0, :cond_block

    :goto_forward
    iget-object v0, p0, Lcom/android/server/pm/HonorApexBinderProxy;->mRemote:Landroid/os/IBinder;

    invoke-interface {v0, p1, p2, p3, p4}, Landroid/os/IBinder;->transact(ILandroid/os/Parcel;Landroid/os/Parcel;I)Z

    move-result v0

    return v0

    :cond_block
    new-instance v0, Landroid/os/RemoteException;

    const-string v1, "honorlineage: blocked non-read IApexService transaction"

    invoke-direct {v0, v1}, Landroid/os/RemoteException;-><init>(Ljava/lang/String;)V

    throw v0
.end method

.method public unlinkToDeath(Landroid/os/IBinder$DeathRecipient;I)Z
    .locals 1

    iget-object v0, p0, Lcom/android/server/pm/HonorApexBinderProxy;->mRemote:Landroid/os/IBinder;

    invoke-interface {v0, p1, p2}, Landroid/os/IBinder;->unlinkToDeath(Landroid/os/IBinder$DeathRecipient;I)Z

    move-result v0

    return v0
.end method

.method public static appendGuestApexInfos([Landroid/apex/ApexInfo;)[Landroid/apex/ApexInfo;
    .locals 7

    if-nez p0, :cond_has_arr

    const/4 v0, 0x0

    return-object v0

    :cond_has_arr
    new-instance v0, Ljava/io/File;

    const-string v1, "/system_ext/etc/com.android.nfcservices.apex"

    invoke-direct {v0, v1}, Ljava/io/File;-><init>(Ljava/lang/String;)V

    invoke-virtual {v0}, Ljava/io/File;->isFile()Z

    move-result v0

    if-eqz v0, :cond_ret_orig

    new-instance v0, Ljava/io/File;

    const-string v1, "/apex/com.android.nfcservices/apex_manifest.pb"

    invoke-direct {v0, v1}, Ljava/io/File;-><init>(Ljava/lang/String;)V

    invoke-virtual {v0}, Ljava/io/File;->isFile()Z

    move-result v0

    if-eqz v0, :cond_ret_orig

    array-length v1, p0

    const/4 v0, 0x0

    const-string v2, "com.android.nfcservices"

    :loop_check
    if-ge v0, v1, :cond_append

    aget-object v3, p0, v0

    if-eqz v3, :cond_next

    iget-object v3, v3, Landroid/apex/ApexInfo;->moduleName:Ljava/lang/String;

    invoke-virtual {v2, v3}, Ljava/lang/String;->equals(Ljava/lang/Object;)Z

    move-result v3

    if-eqz v3, :cond_next

    return-object p0

    :cond_next
    add-int/lit8 v0, v0, 0x1

    goto :loop_check

    :cond_append
    add-int/lit8 v0, v1, 0x1

    new-array v0, v0, [Landroid/apex/ApexInfo;

    const/4 v3, 0x0

    invoke-static {p0, v3, v0, v3, v1}, Ljava/lang/System;->arraycopy(Ljava/lang/Object;ILjava/lang/Object;II)V

    new-instance v3, Landroid/apex/ApexInfo;

    invoke-direct {v3}, Landroid/apex/ApexInfo;-><init>()V

    iput-object v2, v3, Landroid/apex/ApexInfo;->moduleName:Ljava/lang/String;

    const-string v4, "/system_ext/etc/com.android.nfcservices.apex"

    iput-object v4, v3, Landroid/apex/ApexInfo;->modulePath:Ljava/lang/String;

    iput-object v4, v3, Landroid/apex/ApexInfo;->preinstalledModulePath:Ljava/lang/String;

    const-wide/32 v4, 0x158478a0

    iput-wide v4, v3, Landroid/apex/ApexInfo;->versionCode:J

    const-string v4, ""

    iput-object v4, v3, Landroid/apex/ApexInfo;->versionName:Ljava/lang/String;

    const/4 v4, 0x1

    iput-boolean v4, v3, Landroid/apex/ApexInfo;->isFactory:Z

    iput-boolean v4, v3, Landroid/apex/ApexInfo;->isActive:Z

    iput-boolean v4, v3, Landroid/apex/ApexInfo;->hasClassPathJars:Z

    iput-byte v4, v3, Landroid/apex/ApexInfo;->partition:B

    aput-object v3, v0, v1

    return-object v0

    :cond_ret_orig
    return-object p0
.end method

.method public static appendHonorResLibrary(Landroid/content/pm/ApplicationInfo;)V
    .locals 6

    if-nez p0, :cond_has_ai

    return-void

    :cond_has_ai
    iget-object v0, p0, Landroid/content/pm/ApplicationInfo;->packageName:Ljava/lang/String;

    if-nez v0, :cond_has_pkg

    return-void

    :cond_has_pkg
    const-string v1, "com.hihonor.camera"

    invoke-virtual {v1, v0}, Ljava/lang/String;->equals(Ljava/lang/Object;)Z

    move-result v1

    if-nez v1, :cond_match

    const-string v1, "com.hihonor.cameraextension"

    invoke-virtual {v1, v0}, Ljava/lang/String;->equals(Ljava/lang/Object;)Z

    move-result v1

    if-nez v1, :cond_match

    return-void

    :cond_match
    const-string v1, "/system_ext/framework/framework-res-hnext.apk"

    new-instance v2, Ljava/io/File;

    invoke-direct {v2, v1}, Ljava/io/File;-><init>(Ljava/lang/String;)V

    invoke-virtual {v2}, Ljava/io/File;->isFile()Z

    move-result v2

    if-eqz v2, :cond_ret

    iget-object v2, p0, Landroid/content/pm/ApplicationInfo;->sharedLibraryFiles:[Ljava/lang/String;

    if-nez v2, :cond_has_arr

    const/4 v3, 0x1

    new-array v3, v3, [Ljava/lang/String;

    const/4 v4, 0x0

    aput-object v1, v3, v4

    iput-object v3, p0, Landroid/content/pm/ApplicationInfo;->sharedLibraryFiles:[Ljava/lang/String;

    return-void

    :cond_has_arr
    array-length v3, v2

    const/4 v4, 0x0

    :loop_dup
    if-ge v4, v3, :cond_append

    aget-object v5, v2, v4

    invoke-virtual {v1, v5}, Ljava/lang/String;->equals(Ljava/lang/Object;)Z

    move-result v5

    if-eqz v5, :cond_next

    return-void

    :cond_next
    add-int/lit8 v4, v4, 0x1

    goto :loop_dup

    :cond_append
    add-int/lit8 v4, v3, 0x1

    new-array v4, v4, [Ljava/lang/String;

    const/4 v5, 0x0

    invoke-static {v2, v5, v4, v5, v3}, Ljava/lang/System;->arraycopy(Ljava/lang/Object;ILjava/lang/Object;II)V

    aput-object v1, v4, v3

    iput-object v4, p0, Landroid/content/pm/ApplicationInfo;->sharedLibraryFiles:[Ljava/lang/String;

    :cond_ret
    return-void
.end method
