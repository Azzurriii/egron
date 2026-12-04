#!/usr/bin/env python3
"""Builds Resources/Trackers/trackers.json from the Exodus Privacy tracker list (ODbL 1.0).

Each pick must be one of the tracker's network signature hosts or a parent domain of one of them, so every
domain in the output is taken from Exodus. Company, category and `needed` are our annotations.

Never pick a domain that also serves a sign-in, update, payment or AI service, or the vendor's own dashboard:
where a vendor's sign-in shares its domain, pick only the collector hosts Exodus lists, or leave the vendor out.
TrackerListTests checks a set of such hosts.

Usage:
  curl -o exodus.json https://reports.exodus-privacy.eu.org/api/trackers
  python3 scripts/build-trackers.py exodus.json Resources/Trackers/trackers.json
"""
import json, re, sys

# exodus id: (tracker name, company, category, [domains], needed)
PICKS = [
    (48, "Google Analytics", "Google", "analytics", ["google-analytics.com"], False),
    (49, "Firebase Analytics", "Google", "analytics", ["firebaselogging-pa.googleapis.com"], False),
    (27, "Crashlytics", "Google", "crashReporting", ["crashlytics.com"], False),
    (5, "DoubleClick", "Google", "advertising", ["2mdn.net", "doubleclick.net", "doubleclick.com"], False),
    (312, "AdMob", "Google", "advertising", ["googlesyndication.com", "mobileads.google.com"], False),
    (105, "Google Tag Manager", "Google", "analytics", ["googletagmanager.com", "googletagservices.com"], False),
    (26, "HockeyApp", "Microsoft", "crashReporting", ["hockeyapp.net"], False),
    (43, "Adobe Analytics", "Adobe", "analytics", ["omtrdc.net"], False),
    (40, "Adobe Audience Manager", "Adobe", "advertising", ["demdex.net"], False),
    (125, "Amplitude", "Amplitude", "analytics", ["api.amplitude.com"], False),
    (118, "Mixpanel", "Mixpanel", "analytics", ["api.mixpanel.com", "decide.mixpanel.com", "switchboard.mixpanel.com"], False),
    (62, "Segment", "Twilio", "analytics", ["api.segment.io"], False),
    (130, "New Relic", "New Relic", "analytics", ["mobile-collector.newrelic.com", "js-agent.newrelic.com", "nr-data.net"], False),
    (194, "AppDynamics", "Cisco", "analytics", ["eum-appdynamics.com"], False),
    (72, "AppLovin", "AppLovin", "advertising", ["applvn.com"], False),
    (127, "Kochava", "Kochava", "analytics", ["control.kochava.com", "kvinit-prod.api.kochava.com"], False),
    (260, "Singular", "Singular", "analytics", ["apsalar.com"], False),
    (25, "Flurry", "Yahoo", "analytics", ["flurry.com"], False),
    (16, "Localytics", "Upland Software", "analytics", ["analytics.localytics.com", "profile.localytics.com"], False),
    (174, "CleverTap", "CleverTap", "analytics", ["wzrkt.com"], False),
    (268, "MoEngage", "MoEngage", "analytics", ["apiv2.moengage.com"], False),
    (140, "AppMetrica", "Yandex", "analytics", ["appmetrica.yandex.com", "report.appmetrica.yandex.net",
                                                 "analytics.mobile.yandex.net", "mc.yandex.ru"], False),
    (119, "Umeng", "Alibaba", "analytics", ["alog.umeng.com", "alogs.umeng.com", "ar.umeng.com", "oc.umeng.com", "uop.umeng.com"], False),
    (190, "Bugly", "Tencent", "crashReporting", ["bugly.qq.com"], False),
    (293, "TalkingData", "TalkingData", "analytics", ["xdrig.com"], False),
    (95, "Amazon Mobile Analytics", "Amazon", "analytics", ["mobileanalytics.us-east-1.amazonaws.com"], False),
    (133, "Quantcast", "Quantcast", "advertising", ["quantcast.net"], False),
    (267, "Chartbeat", "Chartbeat", "analytics", ["chartbeat.net"], False),
    (31, "AT Internet", "Piano", "analytics", ["ati-host.net"], False),
    (197, "INFOnline", "INFOnline", "analytics", ["ioam.de"], False),
    (227, "Gemius", "Gemius", "analytics", ["gemius.pl"], False),
    (202, "Conviva", "Conviva", "analytics", ["cws.conviva.com"], False),
    (129, "Webtrends", "Webtrends", "analytics", ["dc.webtrends.com"], False),
    (3, "Salesforce Audience Studio", "Salesforce", "advertising", ["krxd.net"], False),
    (153, "Oracle BlueKai", "Oracle", "advertising", ["tags.bluekai.com", "stags.bluekai.com"], False),
    (61, "Moat", "Oracle", "advertising", ["moatads.com"], False),
    (265, "Lotame", "Lotame", "advertising", ["crwdcntrl.net"], False),
    (218, "Integral Ad Science", "Integral Ad Science", "advertising", ["adsafeprotected.com", "iasds01.com"], False),
    (15, "Xandr", "Microsoft", "advertising", ["adnxs.com"], False),
    (145, "Magnite", "Magnite", "advertising", ["ads.rubiconproject.com", "fastlane.rubiconproject.com", "optimized-by.rubiconproject.com",
                                                "pixel.rubiconproject.com", "stats.aws.rubiconproject.com", "tap2-cdn.rubiconproject.com",
                                                "video-ads.rubiconproject.com"], False),
    (236, "PubMatic", "PubMatic", "advertising", ["ads.pubmatic.com", "aktrack.pubmatic.com", "gads.pubmatic.com", "image2.pubmatic.com",
                                         "simage2.pubmatic.com"], False),
    (210, "OpenX", "OpenX", "advertising", ["openx.net"], False),
    (157, "Adform", "Adform", "advertising", ["adform.net", "adformdsp.net"], False),
    (22, "Sizmek", "Amazon", "advertising", ["serving-sys.com"], False),
    (6, "Weborama", "Weborama", "advertising", ["weborama.net"], False),
    (121, "Unity Ads", "Unity", "advertising", ["unityads.unity3d.com", "api.uca.cloud.unity3d.com", "config.uca.cloud.unity3d.com",
                                                "stats.unity3d.com"], False),
    (110, "ironSource Ads", "Unity", "advertising", ["supersonicads.com", "ssacdn.com"], False),
    (169, "Vungle", "Liftoff", "advertising", ["api.vungle.com", "ads.api.vungle.com", "bd.vungle.com", "cdn-lb.vungle.com", "data.vungle.com",
                                                "ingest.vungle.com", "ssl.vungle.com", "v.vungle.com"], False),
    (199, "Tapjoy", "Unity", "advertising", ["tapjoyads.com"], False),
    (90, "AdColony", "Digital Turbine", "advertising", ["adc3-launch.adcolony.com", "ads30.adcolony.com", "androidads20.adcolony.com",
                                                     "androidads21.adcolony.com", "androidads23.adcolony.com", "events3alt.adcolony.com",
                                                     "wd.adcolony.com"], False),
    (104, "Fyber", "Digital Turbine", "advertising", ["adproxy.fyber.com", "banner.fyber.com", "engine.fyber.com", "interstitial.fyber.com",
                                                     "mbe-cdn.fyber.com", "offer.fyber.com", "tracker.fyber.com", "video.fyber.com",
                                                     "video-interstitial-assets-cdn.fyber.com"], False),
    (106, "InMobi", "InMobi", "advertising", ["w.inmobi.com", "config.inmobi.com", "config-ltvp.inmobi.com", "inmobicdn.net"], False),
    (35, "MoPub", "AppLovin", "advertising", ["mopub.com"], False),
    (34, "Ogury", "Ogury", "advertising", ["presage.io"], False),
    (83, "Smaato", "Verve Group", "advertising", ["smaato.net"], False),
    (200, "Mintegral", "Mobvista", "advertising", ["rayjump.com"], False),
    (162, "Appodeal", "Appodeal", "advertising", ["appodealx.com"], False),
    (195, "Start.io", "Start.io", "advertising", ["startappservice.com", "startappnetwork.com"], False),
    (181, "Foursquare Pilgrim", "Foursquare", "location", ["sdk.foursquare.com"], False),
    # Off the list entirely: every Exodus domain of these also serves the vendor's sign-in, dashboard or website.
    # They are reported (OFF_LIST below) and the Trackers switch can block them for one app.
    (12, "AppsFlyer", "AppsFlyer", "analytics", [], False),
    (52, "Adjust", "AppLovin", "analytics", [], False),
    (17, "Braze", "Braze", "analytics", [], False),
    (32, "Tealium", "Tealium", "analytics", [], False),
    (300, "Heap", "Contentsquare", "analytics", [], False),
    (56, "comScore", "comScore", "analytics", [], False),
    (170, "Criteo", "Criteo", "advertising", [], False),
    (173, "Taboola", "Taboola", "advertising", [], False),
    (11, "Outbrain", "Outbrain", "advertising", [], False),
    (230, "Teads", "Teads", "advertising", [], False),
    (53, "Chartboost", "Chartboost", "advertising", [], False),
    (57, "Cuebiq", "Cuebiq", "location", [], False),
    # Needed: blocking these breaks what the app does for you (push notifications, opening shared links).
    (193, "OneSignal", "OneSignal", "messaging", ["onesignal.com"], True),
    (123, "Airship", "Airship", "messaging", ["device-api.urbanairship.com"], True),
    (167, "Branch", "Branch Metrics", "analytics", ["api.branch.io"], True),
]

# exodus id: domains that also serve the vendor's own sign-in, dashboard or website (checked by hand, see
# TrackerListTests), or links people click (googleadservices.com: sponsored search results). Reported and blockable
# for one app from the Trackers report, never on the Known Trackers list.
OFF_LIST = {
    312: ["googleadservices.com"],
    12: ["appsflyer.com"],
    52: ["adjust.com"],          # adj.st and go.link are its click-through links, so they are left out entirely
    72: ["applovin.com"],
    17: ["appboy.com"],
    32: ["tealiumiq.com", "tiqcdn.com"],
    300: ["heapanalytics.com"],
    56: ["comscore.com"],
    170: ["criteo.com"],
    173: ["taboola.com"],
    11: ["outbrain.com"],
    230: ["teads.tv"],
    53: ["chartboost.com"],
    57: ["cuebiq.com"],
    119: ["umeng.com"],
    153: ["bluekai.com"],
    145: ["rubiconproject.com"],
    236: ["pubmatic.com"],
    169: ["vungle.com"],
    199: ["tapjoy.com"],
    90: ["adcolony.com"],
    104: ["fyber.com"],
    106: ["inmobi.com"],
    162: ["appodeal.com"],
}

def signature_hosts(sig):
    hosts = []
    for alt in sig.split("|"):
        h = alt.replace("\\", "").lstrip(".*").lstrip(".").strip().lower()
        if re.fullmatch(r"[a-z0-9-]+(\.[a-z0-9-]+)+", h):
            hosts.append(h)
    return hosts

def main(src, dst):
    exodus = json.load(open(src))["trackers"]
    companies = {}
    for eid, name, company, category, domains, needed in PICKS:
        t = exodus[str(eid)]
        hosts = signature_hosts(t["network_signature"])
        off = OFF_LIST.get(eid, [])
        for d in domains + off:
            ok = any(h == d or h.endswith("." + d) for h in hosts)
            if not ok:
                sys.exit(f"{d} is not from Exodus tracker {eid} ({t['name']}): {hosts}")
        if not domains and not off:
            sys.exit(f"tracker {eid} ({name}) has no domains")
        entry = {"name": name, "category": category, "exodusID": eid}
        if domains: entry["domains"] = sorted(domains)
        if off: entry["offListDomains"] = sorted(off)
        if needed: entry["needed"] = True
        companies.setdefault(company, []).append(entry)
    unused = set(OFF_LIST) - {p[0] for p in PICKS}
    if unused: sys.exit(f"OFF_LIST names trackers that are not picked: {unused}")
    out = {
        "version": 1,
        "source": "Exodus Privacy tracker database, https://reports.exodus-privacy.eu.org/en/trackers/",
        "license": "Open Database License 1.0, see trackers-LICENSE.txt",
        "companies": [{"name": c, "trackers": sorted(ts, key=lambda t: t["name"].lower())}
                      for c, ts in sorted(companies.items(), key=lambda kv: kv[0].lower())],
    }
    with open(dst, "w") as f:
        json.dump(out, f, indent=2, ensure_ascii=False)
        f.write("\n")
    n = sum(len(t.get("domains", [])) for ts in companies.values() for t in ts)
    m = sum(len(t.get("offListDomains", [])) for ts in companies.values() for t in ts)
    print(f"{len(PICKS)} trackers, {len(companies)} companies, {n} listed domains, {m} reported only")

main(*sys.argv[1:])
