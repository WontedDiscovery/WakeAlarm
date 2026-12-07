// Firebase 設定：照 SETUP_FRIENDS.md 建好專案後，把兩個值貼進來。
// 這兩個值不是密碼（App 裡本來就會帶著），真正的保護是 Firestore 安全規則。
// 兩個都留空 = 好友功能顯示「尚未設定」，其他功能完全不受影響。
const kFirebaseApiKey = 'AIzaSyClBwLP_MTcBRpsKSo1Tma5pV9fXz554Ik'; // 例如 AIzaSy...（專案設定 → 一般 → 網頁 API 金鑰）
const kFirebaseProjectId = 'wakealarm-19876'; // 例如 wake-alarm-12345（專案 ID）
