package kz.ncanode.integration

import com.fasterxml.jackson.databind.ObjectMapper
import kz.ncanode.common.IntegrationSpecification
import kz.ncanode.configuration.DefaultKeyConfiguration
import kz.ncanode.controller.Pkcs12Controller
import kz.ncanode.dto.request.Pkcs12InfoRequest
import kz.ncanode.dto.request.SignerRequest
import kz.ncanode.dto.response.Pkcs12AliasesResponse
import kz.ncanode.dto.response.VerificationResponse
import kz.ncanode.service.CertificateService
import kz.ncanode.wrapper.KalkanWrapper
import org.springframework.beans.factory.annotation.Autowired
import org.springframework.boot.test.context.SpringBootTest
import org.springframework.test.util.ReflectionTestUtils

import java.nio.file.Files

@SpringBootTest(webEnvironment = SpringBootTest.WebEnvironment.RANDOM_PORT)
class Pkcs12IntegrationTest extends IntegrationSpecification {

    // URI
    private final static String URI_INFO = "/pkcs12/info"
    private final static String URI_ALIASES = "/pkcs12/aliases"

    @Autowired
    CertificateService certificateService

    @Autowired
    KalkanWrapper kalkanWrapper

    @Autowired
    DefaultKeyConfiguration defaultKeyConfiguration

    def setup() {
        configureMockMvc(new Pkcs12Controller(certificateService, kalkanWrapper))
    }

    def "test pkcs12 info"() {
        given:
        def request = Pkcs12InfoRequest.builder()
            .keys([
                SignerRequest.builder()
                    .key(KEY_INDIVIDUAL_VALID_SIGN_2004)
                    .password(KEY_INDIVIDUAL_VALID_SIGN_2004_PASSWORD)
                    .build()
            ])
            .build()

        def requestJson = new ObjectMapper().writeValueAsString(request)

        when:
        def response = doPostQuery(URI_INFO, requestJson, 200, VerificationResponse)

        then:
        response != null
        !response.valid
    }

    def "test pkcs12 aliases"() {
        given:
        def request = Pkcs12InfoRequest.builder()
            .keys([
                SignerRequest.builder()
                    .key(KEY_INDIVIDUAL_VALID_SIGN_2004)
                    .password(KEY_INDIVIDUAL_VALID_SIGN_2004_PASSWORD)
                    .build()
            ])
            .build()

        def requestJson = new ObjectMapper().writeValueAsString(request)

        when:
        def response = doPostQuery(URI_ALIASES, requestJson, 200, Pkcs12AliasesResponse)

        then:
        response != null
        response.getAliases().size() == 1
        response.getAliases().get(0).get(0) == 'e3fe35adda3b45cbea3a3f1ed48f263dc55c556e'
    }

    def "pkcs12 info and aliases use the default key when keys are omitted"() {
        given:
        def oldPath = defaultKeyConfiguration.defaultKeyPath
        def oldPassword = defaultKeyConfiguration.defaultKeyPassword
        def keyFile = Files.createTempFile('default-key', '.p12')
        Files.write(keyFile, KEY_INDIVIDUAL_VALID_SIGN_2004.decodeBase64())
        ReflectionTestUtils.setField(defaultKeyConfiguration, 'defaultKeyPath', keyFile.toString())
        ReflectionTestUtils.setField(defaultKeyConfiguration, 'defaultKeyPassword', KEY_INDIVIDUAL_VALID_SIGN_2004_PASSWORD)

        when:
        def info = doPostQuery(URI_INFO, body, 200, VerificationResponse)
        def aliases = doPostQuery(URI_ALIASES, body, 200, Pkcs12AliasesResponse)

        then:
        info.signers.size() == 1
        aliases.aliases.get(0).get(0) == 'e3fe35adda3b45cbea3a3f1ed48f263dc55c556e'

        cleanup:
        ReflectionTestUtils.setField(defaultKeyConfiguration, 'defaultKeyPath', oldPath)
        ReflectionTestUtils.setField(defaultKeyConfiguration, 'defaultKeyPassword', oldPassword)
        Files.deleteIfExists(keyFile)

        where:
        body << ['{}', '{"keys": []}']
    }
}
