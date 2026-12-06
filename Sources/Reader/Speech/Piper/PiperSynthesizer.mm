#import "PiperSynthesizer.h"

#include <array>
#include <memory>
#include <string>
#include <vector>

#include "onnxruntime_cxx_api.h"

static NSString *const PiperErrorDomain = @"com.kabuki.chytach.piper";

static NSError *PiperError(NSInteger code, const char *message) {
    return [NSError errorWithDomain:PiperErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey:
                                          [NSString stringWithUTF8String:message]}];
}

@implementation PiperSynthesizer {
    std::unique_ptr<Ort::Env> _environment;
    std::unique_ptr<Ort::Session> _session;
    // `Ort::MemoryInfo` без конструктора за замовчуванням, тож як поле
    // класу тримаємо його лише через указник.
    std::unique_ptr<Ort::MemoryInfo> _memory;
}

- (nullable instancetype)initWithModelPath:(NSString *)path
                                sampleRate:(double)sampleRate
                                     error:(NSError **)error {
    self = [super init];
    if (!self) {
        return nil;
    }

    _sampleRate = sampleRate;
    _memory = std::make_unique<Ort::MemoryInfo>(
        Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault));

    try {
        _environment = std::make_unique<Ort::Env>(ORT_LOGGING_LEVEL_ERROR, "chytach");

        Ort::SessionOptions options;
        // Два потоки, не всі: читання вголос іде поряд із гортанням сторінок
        // і вебв'ю, і забирати в них усі ядра означає смикану анімацію.
        // Зміряно, що й на двох синтез іде 29× реального часу.
        options.SetIntraOpNumThreads(2);
        options.SetGraphOptimizationLevel(GraphOptimizationLevel::ORT_ENABLE_ALL);

        _session = std::make_unique<Ort::Session>(
            *_environment, path.fileSystemRepresentation, options);
    } catch (const Ort::Exception &failure) {
        if (error) {
            *error = PiperError(1, failure.what());
        }
        return nil;
    }

    return self;
}

- (nullable NSData *)synthesizeTokens:(const int64_t *)tokens
                                count:(NSUInteger)count
                              speaker:(int64_t)speaker
                          lengthScale:(float)lengthScale
                                error:(NSError **)error {
    if (count == 0) {
        return [NSData data];
    }

    try {
        int64_t length = static_cast<int64_t>(count);
        // Порядок у `scales` саме такий: шум, тривалість, шум тривалості.
        // Значення з конфіга моделі; тривалість підміняємо темпом читача.
        float scales[3] = {0.667f, lengthScale, 0.8f};

        std::array<int64_t, 2> tokensShape{1, length};
        std::array<int64_t, 1> scalarShape{1};
        std::array<int64_t, 1> scalesShape{3};

        std::vector<Ort::Value> inputs;
        inputs.push_back(Ort::Value::CreateTensor<int64_t>(
            *_memory, const_cast<int64_t *>(tokens), count,
            tokensShape.data(), tokensShape.size()));
        inputs.push_back(Ort::Value::CreateTensor<int64_t>(
            *_memory, &length, 1, scalarShape.data(), scalarShape.size()));
        inputs.push_back(Ort::Value::CreateTensor<float>(
            *_memory, scales, 3, scalesShape.data(), scalesShape.size()));
        inputs.push_back(Ort::Value::CreateTensor<int64_t>(
            *_memory, &speaker, 1, scalarShape.data(), scalarShape.size()));

        const char *inputNames[] = {"input", "input_lengths", "scales", "sid"};
        const char *outputNames[] = {"output"};

        auto outputs = _session->Run(Ort::RunOptions{nullptr}, inputNames,
                                     inputs.data(), inputs.size(),
                                     outputNames, 1);
        if (outputs.empty() || !outputs.front().IsTensor()) {
            if (error) {
                *error = PiperError(2, "модель не віддала звук");
            }
            return nil;
        }

        auto &output = outputs.front();
        size_t frames = output.GetTensorTypeAndShapeInfo().GetElementCount();
        const float *samples = output.GetTensorData<float>();
        return [NSData dataWithBytes:samples length:frames * sizeof(float)];
    } catch (const Ort::Exception &failure) {
        if (error) {
            *error = PiperError(3, failure.what());
        }
        return nil;
    }
}

@end
