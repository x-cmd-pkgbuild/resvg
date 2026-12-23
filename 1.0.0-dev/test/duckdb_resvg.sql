-- resvg 的 **duckdb 测试**
-- duckdb 要 -unsigned；扩展文件要有 512 字节元数据尾（tools/add_meta.sh）
LOAD './out/duckdb/resvg.duckdb_extension';
SELECT octet_length(resvg_render('<svg xmlns="http://www.w3.org/2000/svg" width="20" height="10"><rect width="20" height="10" fill="red"/></svg>')) AS png_bytes;
