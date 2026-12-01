package dev.mattest.supplychain.dto.member;

import jakarta.validation.constraints.NotBlank;
import jakarta.validation.constraints.Pattern;
import jakarta.validation.constraints.Size;

public record MemberLoginRequest(
        @NotBlank @Pattern(regexp = "^1[3-9][0-9]{9}$", message = "手机号必须是有效的大陆手机号") String phone,
        @NotBlank @Size(max = 72) String password) {
}
