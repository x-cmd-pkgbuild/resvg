#!/bin/sh
# 断言：输出是 PNG（魔数 89504E47）
#   $1 = 输出文件（原始字节）
out="${1:?用法: assert.sh <输出文件>}"
magic=$(head -c 4 "$out" | od -An -tx1 | tr -d ' \n')
if [ "$magic" != "89504e47" ]; then
    echo "不是 PNG（头四字节 $magic）"
    exit 1
fi
exit 0
