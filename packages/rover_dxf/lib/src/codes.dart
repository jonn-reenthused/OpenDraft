enum GroupValueType { string, double, int16, int32, int64, boolean, binary, handle }

/// Value type of a DXF group code.
GroupValueType groupValueType(int code) {
  if (code >= 0 && code <= 4) return GroupValueType.string;
  if (code == 5 || code == 105) return GroupValueType.handle;
  if (code >= 6 && code <= 9) return GroupValueType.string;
  if (code >= 10 && code <= 59) return GroupValueType.double;
  if (code >= 60 && code <= 79) return GroupValueType.int16;
  if (code >= 90 && code <= 99) return GroupValueType.int32;
  if (code == 100 || code == 101 || code == 102) return GroupValueType.string;
  if (code >= 110 && code <= 149) return GroupValueType.double;
  if (code >= 160 && code <= 169) return GroupValueType.int64;
  if (code >= 170 && code <= 179) return GroupValueType.int16;
  if (code >= 210 && code <= 239) return GroupValueType.double;
  if (code >= 270 && code <= 289) return GroupValueType.int16;
  if (code >= 290 && code <= 299) return GroupValueType.boolean;
  if (code >= 300 && code <= 309) return GroupValueType.string;
  if (code >= 310 && code <= 319) return GroupValueType.binary;
  if (code >= 320 && code <= 369) return GroupValueType.handle;
  if (code >= 370 && code <= 389) return GroupValueType.int16;
  if (code >= 390 && code <= 399) return GroupValueType.handle;
  if (code >= 400 && code <= 409) return GroupValueType.int16;
  if (code >= 410 && code <= 419) return GroupValueType.string;
  if (code >= 420 && code <= 429) return GroupValueType.int32;
  if (code >= 430 && code <= 439) return GroupValueType.string;
  if (code >= 440 && code <= 449) return GroupValueType.int32;
  if (code >= 450 && code <= 459) return GroupValueType.int32;
  if (code >= 460 && code <= 469) return GroupValueType.double;
  if (code >= 470 && code <= 479) return GroupValueType.string;
  if (code >= 480 && code <= 481) return GroupValueType.handle;
  if (code == 999) return GroupValueType.string;
  if (code >= 1000 && code <= 1003) return GroupValueType.string;
  if (code == 1004) return GroupValueType.binary;
  if (code == 1005) return GroupValueType.handle;
  if (code >= 1006 && code <= 1009) return GroupValueType.string;
  if (code >= 1010 && code <= 1059) return GroupValueType.double;
  if (code >= 1060 && code <= 1070) return GroupValueType.int16;
  if (code == 1071) return GroupValueType.int32;
  return GroupValueType.string;
}
