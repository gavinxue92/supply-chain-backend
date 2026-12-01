-- v4 增量迁移：会员账号与会员会话
-- 适用：已上线运行、有真实数据的库（不能用 schema.sql 重建）
-- 特性：可重复执行；只新增表，不修改、不删除任何既有结构
-- 执行：docker compose -f docker-compose.lite.yml exec -T mysql sh -c 'mysql -uroot -p"$MYSQL_ROOT_PASSWORD" supply_chain' < scripts/migrations/2026-11-30-v4-members.sql

CREATE TABLE IF NOT EXISTS members (
    id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT COMMENT '会员主键；与后台账号 admin_users 完全隔离',
    phone VARCHAR(11) NOT NULL COMMENT '中国大陆手机号，注册唯一凭据',
    password_hash VARCHAR(255) NOT NULL COMMENT '密码哈希值；不保存明文密码',
    is_active BOOLEAN NOT NULL DEFAULT TRUE COMMENT '启用状态；停用后禁止登录并使现有会话失效',
    registered_at DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6) COMMENT '注册时间',
    last_login_at DATETIME(6) NULL COMMENT '最近一次成功登录时间',
    created_at DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6) COMMENT '记录创建时间',
    updated_at DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6) ON UPDATE CURRENT_TIMESTAMP(6) COMMENT '记录最近更新时间',
    PRIMARY KEY (id),
    UNIQUE KEY uk_members_phone (phone) COMMENT '保证手机号全局唯一，支持注册查重',
    CONSTRAINT chk_members_phone CHECK (REGEXP_LIKE(phone, '^1[3-9][0-9]{9}$'))
) ENGINE=InnoDB DEFAULT CHARACTER SET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS member_sessions (
    id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT COMMENT '会员会话主键',
    member_id BIGINT UNSIGNED NOT NULL COMMENT '所属会员；外键关联 members.id',
    session_token_hash CHAR(64) NOT NULL COMMENT '会话令牌的 SHA-256 十六进制摘要；不保存原始令牌',
    last_activity_at DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6) COMMENT '最近一次有效请求时间',
    expires_at DATETIME(6) NOT NULL COMMENT '会话绝对过期时间；登录后 7 天',
    created_at DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6) COMMENT '记录创建时间',
    updated_at DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6) ON UPDATE CURRENT_TIMESTAMP(6) COMMENT '记录最近更新时间',
    PRIMARY KEY (id),
    UNIQUE KEY uk_member_sessions_token_hash (session_token_hash) COMMENT '保证会话令牌摘要唯一',
    KEY idx_member_sessions_member (member_id, expires_at) COMMENT '按会员查找有效会话',
    CONSTRAINT fk_member_sessions_member
        FOREIGN KEY (member_id) REFERENCES members (id)
        ON DELETE CASCADE ON UPDATE RESTRICT,
    CONSTRAINT chk_member_sessions_expiry CHECK (expires_at > created_at)
) ENGINE=InnoDB DEFAULT CHARACTER SET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
