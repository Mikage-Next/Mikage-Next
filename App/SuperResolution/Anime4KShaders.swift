// Anime4K v3.2 Upscale CNN x2 (S), converted from the GLSL of
// https://github.com/bloc97/Anime4K to Metal: four small convolutions and a
// depth-to-space pass that doubles the picture.
//
// MIT License

// Copyright (c) 2019-2021 bloc97
// All rights reserved.

// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:

// The above copyright notice and this permission notice shall be included in all
// copies or substantial portions of the Software.

// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
// SOFTWARE.

enum Anime4KShaders {
    /// Follows `SuperResolutionShaders.common`, which declares `RasterData`.
    static let source = #"""
    constexpr sampler anime4kTexel(coord::pixel, address::clamp_to_edge, filter::nearest);
    #define at(x, y) image.sample(anime4kTexel, in.position.xy + float2(x, y))

    fragment half4 anime4k_conv_1(RasterData in [[stage_in]], texture2d<half> image [[texture(0)]]) {
        half4 sum = half4(0.0h);
        sum += half4x4(half4(-0.0057323h, 0.12928h, -0.056849h, 0.1868h), half4(-0.030627h, 0.25602h, 0.053723h, 0.20419h), half4(0.001871h, 0.022848h, -0.041055h, 0.10169h), half4(0.0h)) * at(-1, -1);
        sum += half4x4(half4(0.0094714h, -0.12958h, 0.096014h, 0.21836h), half4(0.00021602h, -0.22998h, 0.23666h, 0.41192h), half4(0.021762h, 0.0047864h, 0.0082334h, 0.10851h), half4(0.0h)) * at(-1, 0);
        sum += half4x4(half4(-0.011564h, -0.18989h, 0.046147h, -0.044767h), half4(0.010506h, -0.26426h, 0.23741h, 0.0027637h), half4(-0.027719h, -0.14202h, -0.01665h, -0.066371h), half4(0.0h)) * at(-1, 1);
        sum += half4x4(half4(0.057809h, -0.11034h, 0.056534h, -0.062925h), half4(0.13881h, -0.1871h, 0.2441h, -0.25326h), half4(0.0032683h, -0.026437h, 0.0023249h, 7.6408e-05h), half4(0.0h)) * at(0, -1);
        sum += half4x4(half4(-0.49111h, 0.4429h, -0.44015h, -0.41175h), half4(-0.87738h, 0.78085h, -1.0929h, -0.59699h), half4(-0.1841h, 0.18514h, -0.11773h, -0.17097h), half4(0.0h)) * at(0, 0);
        sum += half4x4(half4(0.10581h, -0.055948h, -0.034312h, -0.080236h), half4(0.14863h, -0.15394h, -0.18873h, -0.31707h), half4(0.035594h, -0.0039908h, 0.021299h, 0.012844h), half4(0.0h)) * at(0, 1);
        sum += half4x4(half4(-0.040716h, -0.25781h, 0.088967h, -0.12259h), half4(-0.15791h, -0.54011h, 0.29589h, 0.10401h), half4(0.0034131h, -0.10836h, 0.011287h, -0.11889h), half4(0.0h)) * at(1, -1);
        sum += half4x4(half4(0.0049315h, 0.023762h, -0.082248h, 0.12112h), half4(-0.041513h, -0.027994h, -0.58599h, -0.069672h), half4(-0.017248h, 0.0056577h, 0.04319h, 0.055004h), half4(0.0h)) * at(1, 0);
        sum += half4x4(half4(0.37521h, 0.15916h, 0.059709h, 0.19046h), half4(0.81203h, 0.38344h, 0.34366h, 0.5288h), half4(0.16571h, 0.069577h, 0.014023h, 0.0748h), half4(0.0h)) * at(1, 1);
        sum += half4(-0.01051h, -0.0093948h, 0.17684h, 0.027367h);
        return sum;
    }

    fragment half4 anime4k_conv_2(RasterData in [[stage_in]], texture2d<half> image [[texture(0)]]) {
        half4 sum = half4(0.0h);
        sum += half4x4(half4(-0.011029h, 0.058661h, -0.094606h, -0.017665h), half4(-0.022489h, 0.18384h, -0.0039766h, -0.064733h), half4(0.084668h, 0.10667h, 8.0213e-05h, 0.090887h), half4(0.1358h, 0.00097438h, 0.12177h, -0.082185h)) * max(at(-1, -1), half4(0.0h));
        sum += half4x4(half4(0.16063h, -0.1019h, 0.032807h, 0.056219h), half4(-0.0096842h, -0.084643h, 0.17058h, -0.096469h), half4(0.19675h, -0.14501h, 0.093607h, -0.2824h), half4(-0.21377h, 0.10079h, -0.17415h, 0.17331h)) * max(at(-1, 0), half4(0.0h));
        sum += half4x4(half4(-0.06016h, 0.06317h, 0.0046929h, -0.049406h), half4(0.13852h, 0.068307h, -0.058687h, -0.040827h), half4(0.0070528h, -0.035769h, -0.11126h, 0.039155h), half4(-0.073804h, -0.093698h, 0.044712h, 0.096785h)) * max(at(-1, 1), half4(0.0h));
        sum += half4x4(half4(-0.36684h, -0.035951h, -0.24414h, -0.0091597h), half4(0.19335h, -0.099254h, 0.075084h, -0.00076696h), half4(0.65291h, -0.25599h, 0.19828h, 0.0659h), half4(-0.074232h, -0.068968h, 0.0050555h, -0.060273h)) * max(at(0, -1), half4(0.0h));
        sum += half4x4(half4(-0.020688h, -0.83178h, 0.11105h, 0.26454h), half4(0.13655h, 0.37675h, -0.22219h, -0.017519h), half4(0.44553h, 0.9251h, 0.16063h, -0.62011h), half4(0.19367h, -0.069961h, -0.25048h, 0.0080372h)) * max(at(0, 0), half4(0.0h));
        sum += half4x4(half4(0.0051537h, -0.057169h, -0.16111h, 0.25233h), half4(-0.044471h, 0.11997h, 0.14808h, -0.34444h), half4(-0.26213h, -0.2197h, 0.27244h, 0.21051h), half4(-0.079491h, -0.064808h, -0.21208h, -0.0042362h)) * max(at(0, 1), half4(0.0h));
        sum += half4x4(half4(-0.088895h, -0.20169h, 0.19145h, -0.016883h), half4(-0.013283h, 0.07553h, -0.24687h, 0.012453h), half4(-0.065454h, -0.016123h, -0.47316h, 0.070926h), half4(0.092198h, 0.13118h, 0.074736h, 0.0077911h)) * max(at(1, -1), half4(0.0h));
        sum += half4x4(half4(0.58322h, 0.11381h, -0.039766h, 0.31828h), half4(-0.25498h, 0.0013993h, 0.39285h, -0.48512h), half4(-0.39892h, -0.19095h, -0.082146h, -0.20827h), half4(0.020591h, -0.001249h, -0.43986h, 0.14377h)) * max(at(1, 0), half4(0.0h));
        sum += half4x4(half4(0.21917h, 3.4315e-05h, 0.25735h, -0.34333h), half4(0.015721h, 0.26761h, -0.068073h, 0.1504h), half4(-0.23638h, -0.0050233h, -0.13666h, 0.45421h), half4(-0.033573h, -0.084506h, -0.23341h, 0.053491h)) * max(at(1, 1), half4(0.0h));
        sum += half4x4(half4(-0.17482h, 0.057647h, 0.33135h, 0.085075h), half4(-0.17188h, -0.085412h, 0.036796h, -0.13875h), half4(-0.10904h, -0.19007h, -0.060643h, -0.03786h), half4(-0.036696h, 0.078444h, 0.012523h, -0.015629h)) * max(-at(-1, -1), half4(0.0h));
        sum += half4x4(half4(-0.04412h, -0.10332h, 0.1005h, 0.12406h), half4(0.074316h, 0.3011h, -0.17512h, -0.13264h), half4(-0.10193h, 0.078213h, -0.22415h, 0.25552h), half4(0.17881h, -0.13914h, 0.10998h, -0.0016464h)) * max(-at(-1, 0), half4(0.0h));
        sum += half4x4(half4(-0.019116h, -0.15413h, 0.028903h, 0.20832h), half4(0.0037517h, 0.08111h, 0.074919h, -0.17582h), half4(-0.015678h, 0.065042h, 0.088178h, -0.12518h), half4(-0.095374h, 0.028905h, -0.051288h, 0.054334h)) * max(-at(-1, 1), half4(0.0h));
        sum += half4x4(half4(0.28528h, -0.28924h, 0.36805h, 0.21079h), half4(-0.28336h, 0.16797h, -0.086411h, -0.10699h), half4(-0.1609h, 0.12876h, -0.1591h, 0.057348h), half4(0.15883h, 0.0053026h, 0.080675h, 0.050514h)) * max(-at(0, -1), half4(0.0h));
        sum += half4x4(half4(0.17639h, 0.37901h, -0.19589h, -0.020314h), half4(0.26197h, 0.090148h, 0.19697h, -0.41025h), half4(-0.083081h, -0.33279h, -0.22529h, 0.061724h), half4(-0.13657h, -0.13094h, -0.0050866h, 0.089024h)) * max(-at(0, 0), half4(0.0h));
        sum += half4x4(half4(0.05263h, 0.0006297h, 0.16577h, -0.32592h), half4(0.12127h, 0.061543h, -0.10527h, 0.041584h), half4(0.094977h, 0.094162h, -0.22019h, -0.05839h), half4(-0.20739h, 0.057273h, 0.19558h, 0.004208h)) * max(-at(0, 1), half4(0.0h));
        sum += half4x4(half4(0.30006h, 0.18479h, -0.23343h, 0.22456h), half4(-0.016488h, 0.099634h, 0.31621h, -0.15731h), half4(0.095958h, 0.0013775h, 0.48273h, -0.070279h), half4(-0.18764h, -0.26194h, -0.11794h, -0.012174h)) * max(-at(1, -1), half4(0.0h));
        sum += half4x4(half4(0.11799h, -0.13847h, -0.019615h, -0.30112h), half4(0.55012h, 0.34086h, -0.40091h, 0.15707h), half4(0.13051h, 0.051777h, 0.20793h, 0.2339h), half4(-0.22966h, -0.053367h, 0.39116h, -0.032989h)) * max(-at(1, 0), half4(0.0h));
        sum += half4x4(half4(0.054754h, -0.0084857h, -0.24517h, 0.17528h), half4(0.13658h, 0.01048h, 0.076514h, -0.43317h), half4(0.12736h, 0.13805h, 0.12529h, -0.30946h), half4(-0.14424h, 0.084031h, 0.24335h, 0.057288h)) * max(-at(1, 1), half4(0.0h));
        sum += half4(0.012077h, 0.013046h, 0.038078h, -0.029089h);
        return sum;
    }

    fragment half4 anime4k_conv_3(RasterData in [[stage_in]], texture2d<half> image [[texture(0)]]) {
        half4 sum = half4(0.0h);
        sum += half4x4(half4(-0.036115h, -0.069719h, -0.075089h, 0.016036h), half4(0.1212h, 0.24536h, 0.044756h, -0.20664h), half4(0.029636h, -0.15427h, 0.027149h, -0.20795h), half4(0.10171h, 0.077919h, 0.66063h, -0.4633h)) * max(at(-1, -1), half4(0.0h));
        sum += half4x4(half4(-0.005289h, -0.019061h, -0.086601h, -0.022095h), half4(-0.08098h, -0.015143h, -0.18553h, -0.078494h), half4(-0.16294h, -0.201h, -0.083708h, 0.37014h), half4(0.09095h, 0.24872h, 0.24339h, 0.044004h)) * max(at(-1, 0), half4(0.0h));
        sum += half4x4(half4(-0.061406h, -0.017233h, -0.10917h, 0.11203h), half4(0.0407h, -0.019294h, 0.084954h, -0.018134h), half4(0.072096h, 0.01607h, 0.17806h, -0.089538h), half4(0.15809h, 0.1027h, 0.15045h, -0.1553h)) * max(at(-1, 1), half4(0.0h));
        sum += half4x4(half4(0.094868h, -0.040306h, -0.0055916h, -0.048048h), half4(-0.075478h, 0.056607h, 0.02139h, 0.32601h), half4(-0.20805h, -0.099587h, 0.029613h, 0.009213h), half4(-0.2943h, -0.098986h, 0.44471h, -0.89487h)) * max(at(0, -1), half4(0.0h));
        sum += half4x4(half4(-0.12226h, 0.11446h, 0.066669h, 0.18694h), half4(-0.1554h, -0.16587h, 0.29881h, -0.57747h), half4(-0.3461h, 0.11169h, -0.41878h, 0.38076h), half4(0.21294h, 0.096404h, -0.12754h, -0.080261h)) * max(at(0, 0), half4(0.0h));
        sum += half4x4(half4(0.15129h, 0.050088h, 0.092198h, -0.18081h), half4(0.0044571h, -0.046019h, -0.12899h, 0.20305h), half4(0.19601h, 0.046679h, 0.17466h, 0.027673h), half4(0.18442h, 0.068454h, 0.11289h, -0.23284h)) * max(at(0, 1), half4(0.0h));
        sum += half4x4(half4(-0.072962h, -0.066394h, 0.049347h, -0.13864h), half4(0.10396h, 0.081878h, -0.042807h, 0.073909h), half4(0.066283h, 0.037797h, 0.021886h, -0.013147h), half4(0.22377h, 0.36243h, 0.12875h, -0.0023784h)) * max(at(1, -1), half4(0.0h));
        sum += half4x4(half4(0.074945h, 0.16046h, -0.11798h, 0.12911h), half4(0.05476h, -0.095626h, -0.047832h, 0.034939h), half4(0.11817h, 0.037452h, -0.14301h, -0.027357h), half4(-0.05239h, 0.11374h, 0.076868h, 0.010009h)) * max(at(1, 0), half4(0.0h));
        sum += half4x4(half4(-0.023999h, -0.091901h, 0.023882h, 0.031739h), half4(0.0065634h, -0.033717h, -0.11983h, 0.12058h), half4(0.026466h, -0.075171h, -0.077606h, 0.060463h), half4(0.073455h, 0.046038h, 0.21102h, -0.26785h)) * max(at(1, 1), half4(0.0h));
        sum += half4x4(half4(0.15545h, -0.039028h, 0.046304h, -0.25174h), half4(-0.069136h, 0.074765h, 0.0090713h, 0.089964h), half4(-0.2654h, -0.39585h, -0.22156h, 0.20736h), half4(-0.10586h, -0.0039968h, -0.044816h, 0.39545h)) * max(-at(-1, -1), half4(0.0h));
        sum += half4x4(half4(0.61697h, 0.23718h, -0.37885h, -0.74849h), half4(0.02017h, -0.30719h, 1.0966h, -0.20711h), half4(-0.3915h, -0.068436h, -0.065229h, 0.10381h), half4(0.032658h, -0.15138h, 0.12838h, -0.012949h)) * max(-at(-1, 0), half4(0.0h));
        sum += half4x4(half4(-0.23638h, -0.45609h, -0.11949h, -0.14641h), half4(0.1069h, 0.007836h, 0.11864h, -0.13101h), half4(-0.1651h, 0.075027h, 0.08123h, 0.13451h), half4(0.0011891h, 0.052158h, 0.083724h, -0.07085h)) * max(-at(-1, 1), half4(0.0h));
        sum += half4x4(half4(-0.21998h, -0.16489h, -0.029132h, 0.17997h), half4(0.14932h, 0.027494h, 0.0034613h, -0.32077h), half4(0.18699h, 0.14729h, -0.042895h, -0.07612h), half4(0.12508h, -0.14715h, -0.0348h, -0.22754h)) * max(-at(0, -1), half4(0.0h));
        sum += half4x4(half4(-0.53427h, -0.74261h, -0.38295h, 0.4255h), half4(0.46053h, 0.78679h, 0.10623h, -0.041163h), half4(0.51986h, -0.52194h, 0.14809h, -0.41802h), half4(0.068108h, -0.15123h, -0.047409h, 0.13178h)) * max(-at(0, 0), half4(0.0h));
        sum += half4x4(half4(-0.50428h, 0.18221h, 0.35511h, -0.081787h), half4(0.031558h, 0.019284h, 0.0032389h, -0.20513h), half4(-0.053856h, 0.17803h, -0.26206h, 0.28704h), half4(0.0085578h, 0.084014h, -0.027599h, -0.010791h)) * max(-at(0, 1), half4(0.0h));
        sum += half4x4(half4(0.16657h, 0.067647h, 0.093077h, -0.14438h), half4(-0.10017h, 0.0022367h, 0.032509h, -0.052795h), half4(-0.0091787h, -0.019674h, -0.0016697h, -0.15425h), half4(-0.11212h, -0.1108h, 0.011987h, -0.11748h)) * max(-at(1, -1), half4(0.0h));
        sum += half4x4(half4(-0.023022h, -0.058703h, -0.037978h, -0.062434h), half4(-0.1313h, 0.048656h, 0.056839h, 0.10904h), half4(-0.078232h, 0.14785h, 0.058555h, -0.11679h), half4(-0.14002h, 0.073953h, 0.098269h, -0.067105h)) * max(-at(1, 0), half4(0.0h));
        sum += half4x4(half4(0.14906h, 0.030001h, -0.10338h, 0.066297h), half4(-0.16195h, -0.13683h, 0.095631h, 0.0095142h), half4(-0.0094912h, 0.067371h, -0.13934h, 0.15232h), half4(-0.073148h, 0.0076706h, 0.028675h, 0.014213h)) * max(-at(1, 1), half4(0.0h));
        sum += half4(0.018737h, -0.0026039h, 0.05013h, -0.055364h);
        return sum;
    }

    fragment half4 anime4k_conv_4(RasterData in [[stage_in]], texture2d<half> image [[texture(0)]]) {
        half4 sum = half4(0.0h);
        sum += half4x4(half4(0.019101h, -0.014242h, 0.004667h, -0.038651h), half4(0.10673h, 0.0261h, 0.014594h, -0.011881h), half4(0.0040967h, -0.0046263h, 0.0064695h, 0.010875h), half4(-0.033909h, -0.085906h, 0.078614h, 0.019453h)) * max(at(-1, -1), half4(0.0h));
        sum += half4x4(half4(0.20778h, -0.060355h, 0.002384h, -0.064122h), half4(-0.17398h, 0.019293h, -0.097072h, 0.080642h), half4(0.010251h, -0.017382h, 0.0086618h, -0.010996h), half4(0.21943h, -0.11557h, 0.14472h, -0.068836h)) * max(at(-1, 0), half4(0.0h));
        sum += half4x4(half4(0.057943h, -0.063118h, 0.22534h, -0.041593h), half4(-0.020732h, 0.0078772h, 0.041526h, 0.025279h), half4(0.03042h, -0.025138h, 0.024364h, -0.024544h), half4(0.029439h, -0.015507h, 0.081686h, -0.078122h)) * max(at(-1, 1), half4(0.0h));
        sum += half4x4(half4(0.054238h, 0.067609h, -0.0047708h, 0.0043467h), half4(-0.10032h, -0.020499h, 0.042406h, 0.072723h), half4(0.078422h, 0.017946h, -0.02231h, -0.013135h), half4(0.015639h, -0.10002h, 0.1043h, 0.058988h)) * max(at(0, -1), half4(0.0h));
        sum += half4x4(half4(-0.021653h, 0.35797h, 0.059498h, 0.23948h), half4(0.15455h, -0.10017h, -0.19072h, -0.44813h), half4(-0.039746h, 0.045294h, 0.22207h, 0.026223h), half4(-0.097055h, 0.5623h, -0.33541h, -0.017279h)) * max(at(0, 0), half4(0.0h));
        sum += half4x4(half4(-0.053682h, -0.034112h, -0.093999h, 0.15129h), half4(-0.07463h, -0.042021h, 0.0031784h, 0.13482h), half4(-0.077315h, 0.044114h, -0.23086h, 0.060444h), half4(-0.15015h, 0.0018041h, -0.18685h, 0.28125h)) * max(at(0, 1), half4(0.0h));
        sum += half4x4(half4(0.002933h, 0.001596h, 0.00075122h, 0.016544h), half4(-0.048769h, -0.052724h, 0.037885h, 0.049948h), half4(0.015518h, 0.11369h, -0.038158h, -0.01315h), half4(-0.027638h, 0.10772h, -0.041158h, 0.027454h)) * max(at(1, -1), half4(0.0h));
        sum += half4x4(half4(0.016691h, 0.010204h, 0.040789h, 0.016133h), half4(0.033258h, 0.011482h, -0.017287h, -0.072841h), half4(-0.11098h, -0.21042h, 0.0089544h, 0.18987h), half4(0.015375h, -0.20591h, 0.029074h, 0.013117h)) * max(at(1, 0), half4(0.0h));
        sum += half4x4(half4(0.013966h, 0.029872h, 0.0034499h, -0.011344h), half4(0.02212h, -0.0068748h, 0.0093243h, -0.039081h), half4(0.080324h, 0.050809h, 0.035051h, -0.20328h), half4(0.063054h, -0.021959h, 0.038569h, -0.22465h)) * max(at(1, 1), half4(0.0h));
        sum += half4x4(half4(0.046308h, -0.012419h, 0.0076739h, -0.042345h), half4(0.011042h, 0.016994h, -0.018166h, -0.016956h), half4(-0.1324h, 0.017684h, -0.027608h, 0.069993h), half4(-0.028406h, 0.0044142h, 0.0049618h, 0.011085h)) * max(-at(-1, -1), half4(0.0h));
        sum += half4x4(half4(-0.11995h, -0.0074555h, -0.031108h, -0.0099464h), half4(0.0077066h, 0.016603h, 0.032944h, 0.016377h), half4(0.10273h, 0.15566h, -0.24644h, 0.10731h), half4(-0.068236h, 0.05619h, -0.010467h, 0.042693h)) * max(-at(-1, 0), half4(0.0h));
        sum += half4x4(half4(-0.016346h, 0.041954h, -0.10402h, 0.047642h), half4(-0.034603h, -0.0034419h, -0.010458h, 0.015194h), half4(-0.039626h, -0.030031h, 0.16036h, 0.019284h), half4(-0.058777h, 0.016505h, -0.15523h, 0.018162h)) * max(-at(-1, 1), half4(0.0h));
        sum += half4x4(half4(-0.08084h, 0.0024665h, -0.049373h, 0.030371h), half4(0.011332h, -0.014677h, 0.011647h, -0.011427h), half4(0.12493h, 0.066258h, -0.045841h, -0.009693h), half4(-0.012649h, -0.073881h, 0.0087901h, 0.0013845h)) * max(-at(0, -1), half4(0.0h));
        sum += half4x4(half4(-0.33942h, -0.27635h, -0.11831h, -0.063535h), half4(0.20936h, 0.13731h, 0.13444h, 0.074644h), half4(0.059651h, -0.36973h, 0.16444h, -0.37083h), half4(0.064328h, -0.18283h, -0.04449h, -0.13895h)) * max(-at(0, 0), half4(0.0h));
        sum += half4x4(half4(0.13534h, 0.082689h, -0.036757h, -0.14349h), half4(0.018625h, -0.050517h, 0.056703h, 0.0061718h), half4(0.047663h, -0.088188h, 0.23254h, -0.014015h), half4(0.084002h, -0.0073778h, 0.22021h, -0.12366h)) * max(-at(0, 1), half4(0.0h));
        sum += half4x4(half4(0.04361h, 0.046544h, 0.0064863h, -0.033581h), half4(-0.022602h, 0.018139h, -0.011072h, 0.010244h), half4(-0.019815h, -0.1725h, 0.040823h, -0.040132h), half4(0.010126h, 0.020661h, 0.0020435h, -0.010819h)) * max(-at(1, -1), half4(0.0h));
        sum += half4x4(half4(-0.0048102h, -0.11286h, 0.051986h, 0.047886h), half4(-0.02395h, 0.036145h, -0.038204h, 0.052401h), half4(0.022987h, 0.26421h, -0.060769h, -0.09253h), half4(0.031645h, 0.15652h, -0.037934h, -0.0035419h)) * max(-at(1, 0), half4(0.0h));
        sum += half4x4(half4(0.033584h, -0.0052195h, 0.0070609h, -0.065691h), half4(-0.029417h, 0.0096606h, -0.015368h, 0.019905h), half4(-0.10723h, -0.034057h, -0.04434h, 0.26893h), half4(-0.047238h, -0.025898h, 0.0045632h, 0.19318h)) * max(-at(1, 1), half4(0.0h));
        sum += half4(-0.0034673h, -0.0046264h, -0.0046272h, -0.0057769h);
        return sum;
    }

    #undef at

    /// Each pixel of the convolution's result holds a 2x2 block to add to the
    /// smoothly doubled picture.
    fragment half4 anime4k_depth_to_space(RasterData in [[stage_in]],
                                          texture2d<half> image [[texture(0)]],
                                          texture2d<half> detail [[texture(1)]]) {
        constexpr sampler smooth(coord::normalized, address::clamp_to_edge, filter::linear);
        uint2 pixel = uint2(in.position.xy);
        half4 block = detail.read(pixel / 2);
        half add = block[(pixel.y & 1) * 2 + (pixel.x & 1)];
        float2 size = float2(image.get_width(), image.get_height());
        half3 color = image.sample(smooth, in.position.xy / (size * 2.0)).rgb;
        return half4(color + add, 1.0h);
    }
    """#
}
