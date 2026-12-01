package dev.mattest.supplychain.dto.member;

import jakarta.validation.constraints.NotBlank;
import jakarta.validation.constraints.Pattern;
import jakarta.validation.constraints.Size;

public record MemberRegisterRequest(
        @NotBlank @Pattern(regexp = "^1[3-9][0-9]{9}$", message = "手机号必须是有效的大陆手机号") String phone,
        @NotBlank @Size(min = 6, max = 72) @Pattern(regexp = "^[0-9]{6,}$", message = "密码必须是 6 位以上纯数字") String password,
        @NotBlank @Size(max = 72) String confirmPassword) {
}
