package dev.mattest.supplychain.dto.member;

import jakarta.validation.constraints.NotNull;

public record MemberActiveRequest(@NotNull Boolean active) {
}
