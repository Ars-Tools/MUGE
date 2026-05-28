//
//  Raymarch.metal
//  MUGE
//
//  Created by Kota on 12/6/25.
//
#include <metal_stdlib>
using namespace metal;

// ----------------------------------------------------------------
// 1. データ構造の定義
// ----------------------------------------------------------------

// CPU (Swift) から送られてくるデータ
// メモリレイアウトを合わせるため、Swift側でも float time, float aspectRatio の順で定義してください
struct Uniforms {
    float time;
    float aspectRatio;
};

// 頂点シェーダからフラグメントシェーダへ渡すデータ
struct VertexOut {
    float4 position [[position]]; // クリップ座標
    float2 uv;                    // UV座標 (-1.0 ~ 1.0)
};

// ----------------------------------------------------------------
// 2. 頂点シェーダ (Vertex Shader)
// ※これはどのフラグメントシェーダを使う場合でも共通でOKです
// ----------------------------------------------------------------

// 画面全体を覆う矩形（4頂点）の定義
constant float2 quadVertices[] = {
    float2(-1, -1), // 左下
    float2( 1, -1), // 右下
    float2(-1,  1), // 左上
    float2( 1,  1)  // 右上
};

[[vertex]]
VertexOut vertexMain(uint vertexID [[vertex_id]]) {
    VertexOut out;
    
    // vertexID (0~3) に基づいて座標を取得
    float2 pos = quadVertices[vertexID];
    
    // そのままクリップ座標として出力
    out.position = float4(pos, 0, 1);
    
    // UV座標としても同じ値を使う（補正はフラグメント側で行う）
    out.uv = pos;
    
    return out;
}

// ----------------------------------------------------------------
// 3. ユーティリティ関数 (Math Helpers)
// ----------------------------------------------------------------

// GLSLの mod(x, y) と同等の関数
// Metal標準の fmod は負の値の挙動が異なるため、無限繰り返しにはこれが必要
float map_mod(float x, float y) {
    return x - y * floor(x / y);
}

float3 map_mod3(float3 p, float s) {
    return p - s * floor(p / s);
}

// 2D回転行列
float2x2 rot(float a) {
    float s = sin(a), c = cos(a);
    return float2x2(c, -s, s, c);
}

// 距離関数
float map(float3 p, float time) {
    // 空間をねじる
    p.x += sin(p.z * 0.5 + time) * 0.5;
    p.y += cos(p.z * 0.5 + time) * 0.5;
    
    // グリッド状に球体を配置
    // fractを使うことで mod(p, 1.0) と同等の繰り返しを行う
    float3 q = fract(p) - 0.5;
    
    // 球体のSDF (半径を時間で変化させる)
    float radius = 0.1 + 0.05 * sin(time * 3.0 + p.z);
    return length(q) - radius;
}
// 色変換 (HSV to RGB)
float3 hsv2rgb(float3 c) {
    float4 K = float4(1.0, 2.0 / 3.0, 1.0 / 3.0, 3.0);
    float3 p = abs(fract(c.xxx + K.xyz) * 6.0 - K.www);
    return c.z * mix(K.xxx, clamp(p - K.xxx, 0.0, 1.0), c.y);
}

// ボックスの距離関数 (SDF)
float sdBox(float3 p, float3 b) {
    float3 q = abs(p) - b;
    return length(max(q, 0.0)) + min(max(q.x, max(q.y, q.z)), 0.0);
}

// ----------------------------------------------------------------
// 4. シーン定義 (SDF & Map Function)
// ----------------------------------------------------------------

float map(float3 p) {
    // A. 空間の繰り返し（無限トンネル化）
    // Z方向に 4.0 間隔で空間をループさせる
    float zRepeat = 4.0;
    p.z = map_mod(p.z, zRepeat) - zRepeat * 0.5;

    // B. メンガースポンジ（フラクタル生成）
    float d = sdBox(p, float3(1.0)); // 基本となる大きな箱
    float s = 1.0;
    
    // 3回のイテレーションで穴を開けていく
    for(int m = 0; m < 3; m++) {
        // 空間を分割して折り畳む
        float3 a = map_mod3(p * s, 2.0) - 1.0;
        s *= 3.0;
        float3 r = abs(1.0 - 3.0 * abs(a));
        
        float da = max(r.x, r.y);
        float db = max(r.y, r.z);
        float dc = max(r.z, r.x);
        float c = (min(da, min(db, dc)) - 1.0) / s;
        
        // 既存の形状から十字の穴をくり抜く (max(d, -c) ではなく max(d, c) なのはSDFの性質による)
        d = max(d, c);
    }
    
    return d;
}

// ----------------------------------------------------------------
// 5. フラグメントシェーダ (Fragment Shader)
// ----------------------------------------------------------------

[[fragment, early_fragment_tests]]
float4 fragmentMenger(VertexOut in [[stage_in]],
                      constant float &uni [[buffer(0)]])
{
    // UV座標の取得
    float2 uv = in.uv;
    
    // アスペクト比補正 (横に引き伸ばす)
    uv.x *= 1.6;
    
    // カメラの設定
    // Z方向に時間経過で進ませる
    float3 ro = float3(0.0, 0.0, uni * 2.0);
    float3 rd = normalize(float3(uv, 1.5)); // Z=1.5 は画角(FOV)調整
    
    // 視界を少し回転させて浮遊感を出す
    rd.xy = rot(uni * 0.2) * rd.xy;

    // レイマーチング・ループ
    float t = 0.0;
    float3 col = float3(0.05); // 背景色（暗いグレー）
    
    for(int i = 0; i < 80; i++) { // ループ回数80回
        float3 p = ro + rd * t;
        float d = map(p);
        
        // 衝突判定 (物体表面に非常に近づいたか)
        if(d < 0.001) {
            // 色の計算
            // イテレーション回数(i)を輝度に使って擬似的なアンビエントオクルージョン効果を出す
            float glow = float(i) / 80.0;
            
            // オレンジ色の発光体 (RGB)
            float3 baseColor = float3(1.0, 0.6, 0.2);
            col = baseColor * (1.0 - glow * 0.8);
            
            // 距離フォグ：遠くを暗くして無限の奥行き感を出す
            col *= 1.0 / (1.0 + t * t * 0.05);
            
            break; // 描画終了
        }
        
        t += d; // 安全な距離だけ進む
        
        // 遠すぎる場合は打ち切り
        if(t > 40.0) break;
    }
    
    return float4(col, 1.0);
}


[[fragment]]
float4 fragmentCyber(VertexOut in [[stage_in]],
                     constant float & uni [[buffer(0)]]) {
    float2 uv = in.uv;
    uv.x *= 1;
    
    float3 ro = float3(0.0, 0.0, uni);
    float3 rd = normalize(float3(uv, 0.8)); // FOV広め
    
    float t = 0.0;
    float3 accColor = float3(0.0); // 光の蓄積用
    
    // 加算合成的なレンダリング (Glow effect)
    for(int i = 0; i < 80; i++) {
        float3 p = ro + rd * t;
        float d = map(p, uni);
        
        // 衝突判定そのものよりも、「物体の近くを通ったか」を検知して光らせる
        // dが小さい（物体に近い）ほど強く光る
        float glow = 0.002 / (abs(d) + 0.0001);
        
        // 虹色に変化させる
        float3 tone = hsv2rgb(float3(uni * 0.1 + t * 0.05, 0.8, 1.0));
        accColor += tone * glow;
        
        t += max(d * 0.5, 0.02); // 少しずつ進む（精度より光の蓄積重視）
        if(t > 10.0) break;
    }
    
    return float4(accColor, 1.0);
}


[[fragment]]
float4 fragmentMain(VertexOut in [[stage_in]],
                    constant float & uni [[buffer(0)]]) // buffer(0)でUniformを受け取る
{
    // UV座標の正規化とアスペクト比補正
    float2 uv = in.uv;
    uv.x *= 1;

    // カメラの設定
    // Z方向に時間とともに進ませる
    float3 ro = float3(0.0, 0.0, uni * 2.0);
    float3 rd = normalize(float3(uv, 1.0)); // レイの方向

    // レイトレーシング（Ray Marching）ループ
    float t = 0.0;       // 進んだ総距離
    float3 col = float3(0.0); // 最終的な色
    
    // 最大80ステップ（重ければ減らす）
    for (int i = 0; i < 80; i++) {
        float3 p = ro + rd * t; // 現在のレイの先端位置
        
        float d = map(p);       // SDFで距離を計測
        
        // 衝突判定（十分に物体に近いか？）
        if (d < 0.001) {
            // 光の計算（簡易フォグ）
            // 遠くにあるものほど暗く、近くは明るく
            float fog = 1.0 / (1.0 + t * t * 0.05);
            
            // 色味（オレンジ〜青）
            float3 baseColor = float3(fog, fog * 0.5, fog * 0.2);
            
            // 少しイテレーション回数iを色に混ぜるとディテールが出る
            col = baseColor + float(i) * 0.005;
            break;
        }
        
        t += d; // 安全な距離だけ進む
        
        // 遠すぎる場合は打ち切り (Far Clip)
        if (t > 100.0) break;
    }

    return float4(col, 1.0);
}

// レイマーチングの定数
constant int MAX_MARCHING_STEPS = 128;
constant float MIN_DIST = 0.001;
constant float MAX_DIST = 20.0;
constant float EPSILON = 0.0005; // 法線計算用の微小値

// フラクタル反復計算の定数
constant int JULIA_ITERATIONS = 12; // 反復回数（増やすと詳細になるが重くなる）
constant float ESCAPE_THRESHOLD = 4.0; // 発散判定の閾値(半径の二乗)

// ----------------------------------------------------------------
// 2. ユーティリティ関数 (クォータニオン演算など)
// ----------------------------------------------------------------


// クォータニオンの二乗計算: q = q^2
// ここでは float4 の x成分を実部、yzw成分を虚部ベクトルとして扱う
float4 qSquare(float4 q) {
    float4 r;
    // 実部: x^2 - (y^2 + z^2 + w^2)
    r.x = q.x * q.x - dot(q.yzw, q.yzw);
    // 虚部: 2 * x * (y, z, w)
    r.yzw = 2.0 * q.x * q.yzw;
    return r;
}

// ----------------------------------------------------------------
// 3. 距離関数 (SDF) : クォータニオン・ジュリア集合
// ----------------------------------------------------------------

// p: 空間の座標, c: ジュリア集合の形状を決める定数クォータニオン
float mapJulia(float3 p, float4 c) {
    // 3D座標 p を 4Dクォータニオン z の初期値とする (実部を0、虚部をpとする)
    float4 z = float4(p, 0.0);
    
    // 微分値の大きさ（距離推定に必要）
    float dz2 = 1.0;
    float m2 = dot(z, z); // 現在の大きさの二乗

    // 反復計算ループ
    for(int i = 0; i < JULIA_ITERATIONS; i++) {
        // 微分値の更新 (チェーンルールによる近似: |dz| = 2 * |z| * |dz|)
        // ここでは二乗のまま計算して最後に平方根を取る
        dz2 *= 4.0 * m2;
        
        // z = z^2 + c の計算
        z = qSquare(z) + c;
        
        // 現在の大きさの二乗を更新
        m2 = dot(z, z);
        
        // 発散判定：一定以上遠くへ行ったらループを抜ける
        if(m2 > ESCAPE_THRESHOLD) break;
    }
    
    // 距離推定公式 (Distance Estimator)
    // d ≈ 0.5 * |z| * log(|z|) / |dz|
    float r = sqrt(m2);
    float dr = sqrt(dz2);
    return 0.5 * r * log(r) / dr;
}

// ----------------------------------------------------------------
// 4. 法線の計算
// ----------------------------------------------------------------
// SDFの勾配を数値微分して法線を求める
float3 calcNormal(float3 p, float4 c) {
    float2 e = float2(EPSILON, 0.0);
    return normalize(float3(
        mapJulia(p + e.xyy, c) - mapJulia(p - e.xyy, c),
        mapJulia(p + e.yxy, c) - mapJulia(p - e.yxy, c),
        mapJulia(p + e.yyx, c) - mapJulia(p - e.yyx, c)
    ));
}

// ----------------------------------------------------------------
// 5. シェーダメイン関数
// ----------------------------------------------------------------

// フラグメントシェーダ (Ray Marching Loop)
[[fragment]]
float4 fragmentJulia(VertexOut in [[stage_in]],
                     constant float &uni [[buffer(0)]])
{
    float2 uv = in.uv;
    uv.x *= 1;

    // ジュリア定数 C を時間でアニメーションさせる
    // この値を変えると全く違う形状になる
    float t = uni;
    float4 c = float4(cos(t * 0.5) * 0.6,  // 実部
                      sin(t * 0.7) * 0.4,  // 虚部i
                      cos(t * 0.3) * 0.3,  // 虚部j
                      sin(t * 1.1) * 0.2); // 虚部k
    
    // カメラ設定
    float3 ro = float3(0.0, 0.0, 3.5); // カメラ位置（少し離す）
    float3 rd = normalize(float3(uv, -1.5)); // レイの向き（画面奥方向）
    
    // カメラをゆっくり回転させて立体的に見せる
    float2x2 camRot = rot(t * 0.2);
    ro.xz = camRot * ro.xz;
    rd.xz = camRot * rd.xz;

    // レイマーチング
    float depth = 0.0;
    float d = MAX_DIST;
    
    for(int i = 0; i < MAX_MARCHING_STEPS; i++) {
        float3 p = ro + rd * depth;
        d = mapJulia(p, c); // ジュリア集合のSDFを評価
        
        if(d < MIN_DIST) break; // 衝突
        depth += d;
        if(depth > MAX_DIST) break; // 遠すぎる
    }

    // ライティングとカラーリング
    float3 col = float3(0.0); // 背景色（黒）
    
    if(depth < MAX_DIST) {
        // 衝突点
        float3 p = ro + rd * depth;
        // 法線を計算
        float3 normal = calcNormal(p, c);
        
        // 簡易ライティング (平行光源)
        float3 lightDir = normalize(float3(0.8, 1.0, -0.5));
        
        // Diffuse (拡散反射)
        float diff = clamp(dot(normal, lightDir), 0.1, 1.0);
        
        // Specular (鏡面反射)
        float3 reflectDir = reflect(-lightDir, normal);
        float spec = pow(clamp(dot(-rd, reflectDir), 0.0, 1.0), 16.0);

        // 色の決定: 法線をベースにしつつ、ライティングを乗せる
        // normal * 0.5 + 0.5 で法線を 0.0~1.0 の色空間に変換
        float3 baseColor = normal * 0.5 + 0.5;
        // 少し青紫寄りに調整して神秘的に
        baseColor = mix(baseColor, float3(0.2, 0.0, 0.5), 0.4);
        
        col = baseColor * diff + float3(1.0) * spec * 0.5;
        
        // 距離フォグ (遠くを暗く落とす)
        col *= 1.0 / (1.0 + depth * depth * 0.05);
    }

    return float4(col, 1.0);
}
