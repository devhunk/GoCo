export const CHINA_PROVINCE_META = Object.freeze([
  Object.freeze({ code: "BJ", adcode: "110000", name: "北京市", shortName: "北京", small: true }),
  Object.freeze({ code: "TJ", adcode: "120000", name: "天津市", shortName: "天津", small: true }),
  Object.freeze({ code: "HE", adcode: "130000", name: "河北省", shortName: "河北", small: false }),
  Object.freeze({ code: "SX", adcode: "140000", name: "山西省", shortName: "山西", small: false }),
  Object.freeze({ code: "NM", adcode: "150000", name: "内蒙古自治区", shortName: "内蒙古", small: false }),
  Object.freeze({ code: "LN", adcode: "210000", name: "辽宁省", shortName: "辽宁", small: false }),
  Object.freeze({ code: "JL", adcode: "220000", name: "吉林省", shortName: "吉林", small: false }),
  Object.freeze({ code: "HL", adcode: "230000", name: "黑龙江省", shortName: "黑龙江", small: false }),
  Object.freeze({ code: "SH", adcode: "310000", name: "上海市", shortName: "上海", small: true }),
  Object.freeze({ code: "JS", adcode: "320000", name: "江苏省", shortName: "江苏", small: false }),
  Object.freeze({ code: "ZJ", adcode: "330000", name: "浙江省", shortName: "浙江", small: false }),
  Object.freeze({ code: "AH", adcode: "340000", name: "安徽省", shortName: "安徽", small: false }),
  Object.freeze({ code: "FJ", adcode: "350000", name: "福建省", shortName: "福建", small: false }),
  Object.freeze({ code: "JX", adcode: "360000", name: "江西省", shortName: "江西", small: false }),
  Object.freeze({ code: "SD", adcode: "370000", name: "山东省", shortName: "山东", small: false }),
  Object.freeze({ code: "HA", adcode: "410000", name: "河南省", shortName: "河南", small: false }),
  Object.freeze({ code: "HB", adcode: "420000", name: "湖北省", shortName: "湖北", small: false }),
  Object.freeze({ code: "HN", adcode: "430000", name: "湖南省", shortName: "湖南", small: false }),
  Object.freeze({ code: "GD", adcode: "440000", name: "广东省", shortName: "广东", small: false }),
  Object.freeze({ code: "GX", adcode: "450000", name: "广西壮族自治区", shortName: "广西", small: false }),
  Object.freeze({ code: "HI", adcode: "460000", name: "海南省", shortName: "海南", small: true }),
  Object.freeze({ code: "CQ", adcode: "500000", name: "重庆市", shortName: "重庆", small: false }),
  Object.freeze({ code: "SC", adcode: "510000", name: "四川省", shortName: "四川", small: false }),
  Object.freeze({ code: "GZ", adcode: "520000", name: "贵州省", shortName: "贵州", small: false }),
  Object.freeze({ code: "YN", adcode: "530000", name: "云南省", shortName: "云南", small: false }),
  Object.freeze({ code: "XZ", adcode: "540000", name: "西藏自治区", shortName: "西藏", small: false }),
  Object.freeze({ code: "SN", adcode: "610000", name: "陕西省", shortName: "陕西", small: false }),
  Object.freeze({ code: "GS", adcode: "620000", name: "甘肃省", shortName: "甘肃", small: false }),
  Object.freeze({ code: "QH", adcode: "630000", name: "青海省", shortName: "青海", small: false }),
  Object.freeze({ code: "NX", adcode: "640000", name: "宁夏回族自治区", shortName: "宁夏", small: true }),
  Object.freeze({ code: "XJ", adcode: "650000", name: "新疆维吾尔自治区", shortName: "新疆", small: false }),
  Object.freeze({ code: "TW", adcode: "710000", name: "台湾省", shortName: "台湾", small: true }),
  Object.freeze({ code: "HK", adcode: "810000", name: "香港特别行政区", shortName: "香港", small: true }),
  Object.freeze({ code: "MO", adcode: "820000", name: "澳门特别行政区", shortName: "澳门", small: true }),
]);

export const CHINA_PROVINCE_BY_CODE = Object.freeze(
  Object.fromEntries(CHINA_PROVINCE_META.map((item) => [item.code, item])),
);

export const CHINA_PROVINCE_BY_ADCODE = Object.freeze(
  Object.fromEntries(CHINA_PROVINCE_META.map((item) => [item.adcode, item])),
);

const PROVINCE_ALIAS_MAP = new Map([
  // Direct 2-letter codes
  ["bj", "BJ"], ["tj", "TJ"], ["he", "HE"], ["sx", "SX"], ["nm", "NM"],
  ["ln", "LN"], ["jl", "JL"], ["hl", "HL"], ["sh", "SH"], ["js", "JS"],
  ["zj", "ZJ"], ["ah", "AH"], ["fj", "FJ"], ["jx", "JX"], ["sd", "SD"],
  ["ha", "HA"], ["hb", "HB"], ["hn", "HN"], ["gd", "GD"], ["gx", "GX"],
  ["hi", "HI"], ["cq", "CQ"], ["sc", "SC"], ["gz", "GZ"], ["yn", "YN"],
  ["xz", "XZ"], ["sn", "SN"], ["gs", "GS"], ["qh", "QH"], ["nx", "NX"],
  ["xj", "XJ"], ["tw", "TW"], ["hk", "HK"], ["mo", "MO"],

  // Chinese short names & variants
  ["北京", "BJ"], ["天津", "TJ"], ["河北", "HE"], ["山西", "SX"],
  ["内蒙古", "NM"], ["内蒙", "NM"], ["辽宁", "LN"], ["吉林", "JL"],
  ["黑龙江", "HL"], ["上海", "SH"], ["江苏", "JS"], ["浙江", "ZJ"],
  ["安徽", "AH"], ["福建", "FJ"], ["江西", "JX"], ["山东", "SD"],
  ["河南", "HA"], ["湖北", "HB"], ["湖南", "HN"], ["广东", "GD"],
  ["广西", "GX"], ["海南", "HI"], ["重庆", "CQ"], ["四川", "SC"],
  ["贵州", "GZ"], ["云南", "YN"], ["西藏", "XZ"], ["陕西", "SN"],
  ["甘肃", "GS"], ["青海", "QH"], ["宁夏", "NX"], ["新疆", "XJ"],
  ["台湾", "TW"], ["臺灣", "TW"], ["香港", "HK"], ["澳门", "MO"], ["澳門", "MO"],

  // English / Pinyin / Cloudflare variants
  ["beijing", "BJ"], ["peking", "BJ"],
  ["tianjin", "TJ"],
  ["hebei", "HE"],
  ["shanxi", "SX"],
  ["inner mongolia", "NM"], ["innermongolia", "NM"], ["nei mongol", "NM"], ["neimongol", "NM"], ["neimenggu", "NM"],
  ["liaoning", "LN"],
  ["jilin", "JL"],
  ["heilongjiang", "HL"],
  ["shanghai", "SH"],
  ["jiangsu", "JS"],
  ["zhejiang", "ZJ"],
  ["anhui", "AH"],
  ["fujian", "FJ"],
  ["jiangxi", "JX"],
  ["shandong", "SD"],
  ["henan", "HA"],
  ["hubei", "HB"],
  ["hunan", "HN"],
  ["guangdong", "GD"], ["canton", "GD"],
  ["guangxi", "GX"],
  ["hainan", "HI"],
  ["chongqing", "CQ"],
  ["sichuan", "SC"], ["szechuan", "SC"],
  ["guizhou", "GZ"],
  ["yunnan", "YN"],
  ["tibet", "XZ"], ["xizang", "XZ"],
  ["shaanxi", "SN"], ["shensi", "SN"],
  ["gansu", "GS"],
  ["qinghai", "QH"],
  ["ningxia", "NX"],
  ["xinjiang", "XJ"], ["sinkiang", "XJ"],
  ["taiwan", "TW"],
  ["hong kong", "HK"], ["hongkong", "HK"],
  ["macau", "MO"], ["macao", "MO"],
]);

const COUNTRY_NAME_MAP = Object.freeze({
  CN: "中国大陆",
  HK: "中国香港",
  MO: "中国澳门",
  TW: "中国台湾",
  US: "美国",
  JP: "日本",
  SG: "新加坡",
  GB: "英国",
  CA: "加拿大",
  AU: "澳大利亚",
  DE: "德国",
  FR: "法国",
  KR: "韩国",
  MY: "马来西亚",
  NL: "荷兰",
  SE: "瑞典",
  CH: "瑞士",
  NZ: "新西兰",
  IE: "爱尔兰",
  IT: "意大利",
  ES: "西班牙",
  RU: "俄罗斯",
  TH: "泰国",
  VN: "越南",
  PH: "菲律宾",
  ID: "印度尼西亚",
  IN: "印度",
  BR: "巴西",
  MX: "墨西哥",
  NO: "挪威",
  FI: "芬兰",
  DK: "丹麦",
  BE: "比利时",
  AT: "奥地利",
  PT: "葡萄牙",
  PL: "波兰",
  CZ: "捷克",
  TR: "土耳其",
  AE: "阿联酋",
  SA: "沙特阿拉伯",
  IL: "以色列",
  ZA: "南非",
  AR: "阿根廷",
  CL: "智利",
  UA: "乌克兰",
});

function cleanRegionToken(raw) {
  if (typeof raw !== "string") return "";
  let s = raw.trim().toLowerCase();
  if (!s) return "";
  if (s.startsWith("cn-")) s = s.slice(3).trim();
  // Strip common Chinese administrative suffixes
  s = s.replace(/(特别行政区|维吾尔自治区|壮族自治区|回族自治区|自治区|自治州|省|市|地区)$/g, "");
  // Strip common English administrative suffixes
  s = s
    .replace(/\b(special administrative region|sar|autonomous region|municipality|province|sheng|shi|zhuang|hui|uyghur|uighur)\b/g, " ")
    .replace(/[.,_'-]+/g, " ")
    .replace(/\s+/g, " ")
    .trim();
  return s;
}

export function normalizeChinaProvince(country, region) {
  const c = String(country || "").trim().toUpperCase();
  if (c === "HK") return "HK";
  if (c === "MO") return "MO";
  if (c === "TW") return "TW";
  if (c !== "CN") return null;

  const raw = String(region || "").trim();
  if (!raw) return "CN_UNKNOWN";

  // Try raw lowered first (handles exact tokens like "Inner Mongolia")
  const lowered = raw.toLowerCase();
  if (PROVINCE_ALIAS_MAP.has(lowered)) return PROVINCE_ALIAS_MAP.get(lowered);

  const cleaned = cleanRegionToken(raw);
  if (PROVINCE_ALIAS_MAP.has(cleaned)) return PROVINCE_ALIAS_MAP.get(cleaned);

  const compact = cleaned.replace(/\s+/g, "");
  if (PROVINCE_ALIAS_MAP.has(compact)) return PROVINCE_ALIAS_MAP.get(compact);

  // Prefix fallback for composite strings like "Guangdong Sheng / ..." or "Beijing Municipality"
  for (const [alias, code] of PROVINCE_ALIAS_MAP.entries()) {
    if (alias.length <= 2) continue;
    if (cleaned.startsWith(alias + " ") || lowered.startsWith(alias)) {
      return code;
    }
  }

  return "CN_UNKNOWN";
}

export function chinaProvinceName(code) {
  if (code === "CN_UNKNOWN") return "中国（未知省份）";
  return CHINA_PROVINCE_BY_CODE[code]?.shortName || CHINA_PROVINCE_BY_CODE[code]?.name || String(code || "");
}

export function chinaProvinceFullName(code) {
  if (code === "CN_UNKNOWN") return "中国（未知省份）";
  return CHINA_PROVINCE_BY_CODE[code]?.name || String(code || "");
}

export function countryDisplayName(code) {
  const c = String(code || "").trim().toUpperCase();
  if (!c) return "未知";
  return COUNTRY_NAME_MAP[c] || c;
}

export function isGreaterChinaCountry(country) {
  const c = String(country || "").trim().toUpperCase();
  return c === "CN" || c === "HK" || c === "MO" || c === "TW";
}
