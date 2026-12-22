# Play Data safety and privacy policy: device sync (1.7.0)

Suggested answers for the owner. **Verify against the current Play Console
form and policy before submitting**; this is a draft, not legal advice.

## What leaves the device, and when

Nothing new leaves the device unless the owner turns sync on and links a
device. Then:

| Path | Sent | Who can read it |
|---|---|---|
| Shop Wi-Fi (LAN) | Sealed changes of the shop data (invoices, items, customers and suppliers, payments, stock counts, chosen settings), device id, public keys, device name (phone model) and platform, time, sync positions | Only the linked devices of the same shop. Encrypted on the wire (per-connection keys) and end-to-end. |
| Internet relay (Elmahdi Cloud, `api.almhdy24.com`) | The same sealed changes and sealed snapshots | **Nobody but the linked devices**: end-to-end encrypted; the server cannot decrypt them. It sees: group and device ids, public keys, platform, sizes, times, positions, IP address, the app key and installation key. |

Never sent by sync: passwords and PINs, users and roles, the licence key,
printer and app preferences, diagnostics, attachment files (images, logo,
seals; not transferred in this version).

Retention on the relay: sealed batches 30 days; the newest sealed snapshot
until replaced; pairing messages 5 minutes. Unlinking a device removes its
registration; deleting the sync group (owner) removes its mailbox and
snapshot. Data already on another linked device stays there (it belongs to
the shop).

## Data safety form (suggested)

* **Data collected / shared**: no new data *shared* with third parties. The
  relay only transports end-to-end encrypted data between the user's own
  devices (it is a service provider acting on the user's behalf and cannot
  read it).
* **Data types transmitted off device** (only when the user enables sync):
  * Financial info → *Other financial info* (invoices, payments, balances).
  * Personal info → *Name* and *Phone number* (of the shop's customers and
    suppliers, entered by the user).
  * App info and performance → none new.
  * Device or other IDs → a random sync device id (not the advertising id,
    not hardware ids).
* **Purpose**: App functionality.
* **Optional**: yes (off by default; the user turns it on).
* **Encrypted in transit**: yes (and end-to-end).
* **Deletion**: users can unlink a device or delete sync at any time; the
  relay deletes data after 30 days in any case.
* **Camera** (existing permission): used to scan the linking QR code on the
  PC screen; no image is stored or sent. Requested only when the user opens
  "Scan the code"; a paste fallback exists.
* **New permissions**: `ACCESS_NETWORK_STATE` and
  `CHANGE_WIFI_MULTICAST_STATE` (normal permissions, no user data).

## Privacy policy text (Arabic, draft)

> **مزامنة الأجهزة**
> المزامنة اختيارية ومتوقفة افتراضياً. عند تفعيلها وربط أجهزتك، تُرسل بيانات
> نشاطك التجاري (الفواتير، الأصناف، العملاء والموردين، الدفعات، جرد المخزون،
> وبعض الإعدادات التي تختارها) مشفّرة تشفيراً كاملاً من طرف إلى طرف بين
> الأجهزة التي ربطتها أنت فقط، عبر شبكة الواي فاي في محلك أو عبر خادم المهدي
> كلاود. لا يستطيع الخادم قراءة هذه البيانات؛ يرى فقط معرفات الأجهزة
> والمجموعة وأحجام الرسائل وأوقاتها وعنوان الشبكة.
> تُحذف الرسائل المشفّرة من الخادم بعد 30 يوماً، ويمكنك في أي وقت إلغاء ربط
> أي جهاز أو إيقاف المزامنة وحذفها. لا تُرسل كلمات المرور ولا رموز الدخول ولا
> مفتاح الترخيص ولا إعدادات الطابعة، ولا تُنقل الصور والمرفقات في هذا الإصدار.
> نستخدم الكاميرا فقط لقراءة رمز الربط الظاهر على شاشة الكمبيوتر، ولا نحفظ أو
> نرسل أي صورة.

## Privacy policy text (English, draft)

> **Device sync.** Sync is optional and off by default. When you turn it on and
> link your devices, your business data (invoices, items, customers and
> suppliers, payments, stock counts and settings you choose) is sent
> end-to-end encrypted only between the devices you linked, over your shop
> Wi-Fi or through the Elmahdi Cloud server. The server cannot read this data;
> it only sees device and group identifiers, message sizes and times, and the
> network address. Encrypted messages are deleted from the server after 30
> days, and you can unlink any device or turn sync off and delete it at any
> time. Passwords, PINs, the licence key and printer settings are never sent,
> and pictures and attachments are not transferred in this version. The camera
> is used only to read the linking code shown on the PC screen; no picture is
> stored or sent.
