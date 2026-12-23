package kz.ncanode.dto.request;

import lombok.Data;
import lombok.EqualsAndHashCode;
import lombok.experimental.SuperBuilder;
import lombok.extern.jackson.Jacksonized;

import java.util.List;

@Jacksonized
@EqualsAndHashCode(callSuper = true)
@Data
@SuperBuilder
public class Pkcs12InfoRequest extends VerifyRequest {
    /** Если не задано — используется дефолтный ЭЦП (NCANODE_KEY_PATH). */
    private List<SignerRequest> keys;
}
