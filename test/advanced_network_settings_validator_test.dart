import 'package:flutter_test/flutter_test.dart';
import 'package:vpsing/data/services/advanced_network_settings.dart';
import 'package:vpsing/data/services/advanced_network_settings_validator.dart';
import 'package:vpsing/data/services/route_settings.dart';

void main() {
  const validator = AdvancedNetworkSettingsValidator();

  group('AdvancedNetworkSettings', () {
    test('round trips through JSON', () {
      const settings = AdvancedNetworkSettings(
        dnsMode: DnsOverrideMode.manual,
        dnsTransport: DnsTransport.tls,
        dnsServer: 'tls://dns.example:853',
        dnsStrategy: DnsStrategy.ipv6Only,
        dnsCacheEnabled: false,
        dnsIndependentCache: false,
        dnsFakeIpEnabled: false,
        dnsClientSubnet: '2001:db8::/48',
        tunEnabled: true,
        tunMtu: 1500,
        tunStack: TunStack.mixed,
        tunAutoRoute: true,
        tunStrictRoute: false,
        tunSniff: true,
        tunOverrideDestination: true,
        tunAddresses: ['10.10.0.1/30'],
        tunRouteExclusions: ['192.168.0.0/16'],
        route: RouteOverrideSettings(
          enabled: true,
          finalOutbound: 'proxy',
          autoDetectInterface: false,
          ipMode: RouteIpMode.ipv4Only,
          privateNetworkDirect: true,
          chinaRulesDirect: true,
          blockQuic: true,
          rules: [
            CustomRouteRule(
              match: RouteRuleMatch.domainSuffix,
              values: ['.example.com'],
              outbound: 'proxy',
            ),
          ],
        ),
      );

      final restored = AdvancedNetworkSettings.fromJson(settings.toJson());

      expect(restored.toJson(), settings.toJson());
    });

    test('uses safe defaults for unknown enum values', () {
      final settings = AdvancedNetworkSettings.fromJson({
        'dnsMode': 'unknown',
        'tunStack': 'unknown',
      });

      expect(settings.dnsMode, DnsOverrideMode.subscription);
      expect(settings.tunStack, TunStack.system);
      expect(settings.tunEnabled, isFalse);
      expect(settings.route.enabled, isFalse);
    });
  });

  group('AdvancedNetworkSettingsValidator', () {
    test('accepts valid DoH, TUN and route settings', () {
      const settings = AdvancedNetworkSettings(
        dnsMode: DnsOverrideMode.manual,
        dnsServer: 'https://dns.example:8443/dns-query',
        tunEnabled: true,
        tunMtu: 1500,
        tunAddresses: ['10.20.0.1/30', 'fd00::1/126'],
        tunRouteExclusions: ['192.168.0.0/16'],
        route: RouteOverrideSettings(
          enabled: true,
          rules: [
            CustomRouteRule(
              match: RouteRuleMatch.domainSuffix,
              values: ['.example.com'],
            ),
            CustomRouteRule(
              match: RouteRuleMatch.port,
              values: ['443', '8000-9000'],
            ),
          ],
        ),
      );

      expect(() => validator.validate(settings), returnsNormally);
    });

    test('rejects invalid DNS scheme and CIDR', () {
      expect(
        () => validator.validate(
          const AdvancedNetworkSettings(
            dnsMode: DnsOverrideMode.manual,
            dnsServer: 'http://dns.example/dns-query',
          ),
        ),
        throwsA(isA<AdvancedNetworkSettingsException>()),
      );
      expect(
        () => validator.validate(
          const AdvancedNetworkSettings(dnsClientSubnet: 'not-a-cidr'),
        ),
        throwsA(isA<AdvancedNetworkSettingsException>()),
      );
    });

    test('rejects unusable DNS fallback filters', () {
      for (final filter in <Object>[
        'domain',
        {'geoip': 'false'},
        {'ipcidr': ['192.0.2.0/33']},
        {'domain': 'example.com'},
        {'unknown': true},
      ]) {
        expect(
          () => validator.validate(AdvancedNetworkSettings(dnsUpstreamOverrides: {
            'fallback': ['9.9.9.9'],
            'fallback-filter': filter,
          })),
          throwsA(isA<AdvancedNetworkSettingsException>()),
          reason: '$filter',
        );
      }
      expect(
        () => parseDnsUpstreamOverrides(<String, dynamic>{
          'fallback-filter': {'geoip': false},
        }),
        throwsFormatException,
      );
    });

    test('rejects invalid TUN MTU and address', () {
      expect(
        () => validator.validate(
          const AdvancedNetworkSettings(tunEnabled: true, tunMtu: 900),
        ),
        throwsA(isA<AdvancedNetworkSettingsException>()),
      );
      expect(
        () => validator.validate(
          const AdvancedNetworkSettings(
            tunEnabled: true,
            tunAddresses: ['not-a-cidr'],
          ),
        ),
        throwsA(isA<AdvancedNetworkSettingsException>()),
      );
    });

    test('rejects invalid route values', () {
      expect(
        () => validator.validate(
          const AdvancedNetworkSettings(
            route: RouteOverrideSettings(
              enabled: true,
              rules: [
                CustomRouteRule(
                  match: RouteRuleMatch.ipVersion,
                  values: ['4', '6'],
                ),
                CustomRouteRule(
                  match: RouteRuleMatch.domain,
                  values: ['example.com'],
                ),
              ],
            ),
          ),
        ),
        throwsA(
          isA<AdvancedNetworkSettingsException>().having(
            (error) => error.message,
            'message',
            contains('必须放在自定义规则末尾'),
          ),
        ),
      );
      expect(
        () => validator.validate(
          const AdvancedNetworkSettings(
            route: RouteOverrideSettings(
              enabled: true,
              rules: [
                CustomRouteRule(match: RouteRuleMatch.port, values: ['70000']),
              ],
            ),
          ),
        ),
        throwsA(isA<AdvancedNetworkSettingsException>()),
      );
    });

    test('rejects empty custom rule values', () {
      expect(
        () => validator.validate(
          const AdvancedNetworkSettings(
            route: RouteOverrideSettings(
              enabled: true,
              rules: [
                CustomRouteRule(
                  match: RouteRuleMatch.domainKeyword,
                  values: [],
                ),
              ],
            ),
          ),
        ),
        throwsA(
          isA<AdvancedNetworkSettingsException>().having(
            (error) => error.message,
            'message',
            contains('缺少匹配值'),
          ),
        ),
      );
    });
  });
}
