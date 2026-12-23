"""Rebuild the landmark network from the bundled MediaPipe Tasks model."""
import zipfile
from pathlib import Path
import coremltools as ct
from coremltools.converters.mil import Builder as mb
import numpy as np
import tflite as t

root = Path(__file__).resolve().parent
with zipfile.ZipFile(root.parent/'src/hand.task') as archive:
    model = t.Model.GetRootAsModel(archive.read('hand_landmarks_detector.tflite'), 0)
graph = model.Subgraphs(0)
names = {v:k for k,v in vars(t.BuiltinOperator).items() if isinstance(v,int)}

@mb.program(input_specs=[mb.TensorSpec(shape=(1,3,224,224))],opset_version=ct.target.macOS14)
def network(image):
    values = {0:image}
    for i in range(graph.OperatorsLength()):
        op = graph.Operators(i)
        name = names[model.OperatorCodes(op.OpcodeIndex()).BuiltinCode()]
        inputs = list(map(int, op.InputsAsNumpy()))
        out = int(op.Outputs(0))
        if name == 'DEQUANTIZE':
            tensor = graph.Tensors(inputs[0])
            assert tensor.Type() == t.TensorType.FLOAT16
            data = model.Buffers(tensor.Buffer()).DataAsNumpy()
            y = data.view(np.float16).reshape(tensor.ShapeAsNumpy()).astype(np.float32)
        elif name in ('CONV_2D','DEPTHWISE_CONV_2D'):
            x,w,b = [values[k] for k in inputs]
            depth = name == 'DEPTHWISE_CONV_2D'
            opt = t.DepthwiseConv2DOptions() if depth else t.Conv2DOptions()
            tab = op.BuiltinOptions()
            opt.Init(tab.Bytes,tab.Pos)
            assert opt.Padding()==t.Padding.SAME and opt.FusedActivationFunction() in (0,3)
            w = w.transpose(3,0,1,2) if depth else w.transpose(0,3,1,2)
            y = mb.conv(x=x,weight=w,bias=b,strides=[opt.StrideH(),opt.StrideW()],
                        groups=w.shape[0] if depth else 1,pad_type='same')
            if opt.FusedActivationFunction()==3:
                y = mb.relu6(x=y)
        elif name=='ADD':
            y = mb.add(x=values[inputs[0]],y=values[inputs[1]])
        elif name=='MEAN':
            y = mb.reduce_mean(x=values[inputs[0]],axes=[2,3])
        elif name=='FULLY_CONNECTED':
            x,w,b = [values[k] for k in inputs]
            y = mb.linear(x=x,weight=w,bias=b)
        elif name=='LOGISTIC':
            y = mb.sigmoid(x=values[inputs[0]])
        else:
            raise ValueError(name)
        values[out]=y
    return tuple(mb.identity(x=values[int(k)],name=n) for k,n in
                 zip(graph.OutputsAsNumpy(),['points','presence','handedness','world']))

result = ct.convert(network,inputs=[ct.ImageType(name='image',shape=(1,3,224,224),scale=1/255)],
                    minimum_deployment_target=ct.target.macOS14,skip_model_load=True)
result.short_description = "MediaPipe hand landmarks converted for HardLight"
result.save(str(root/'Landmarks.mlpackage'))
