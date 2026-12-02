import json
def W(**k):
    base=dict(home_chill=1,home_cook_eat=1,home_balcony=0.6,home_wander=0.8,stroll=1,observe=0.6,rest=0.6,univ=1,market=1,stadium_play=0.6,stadium_watch=0.6,meet=0.5)
    base.update(k); return base
def T(c,s,e,d,k,h): return dict(curiosity=c,sociability=s,energy=e,discipline=d,calm=k,humor=h)
def talk(street,univ,market,stadium): return dict(street=street,univ=univ,market=market,stadium=stadium)

R=[]
def add(i,id,name,ar,color,summary,style,values,traits,wake,sleep,weights,skills,know,goals,dialogue,mem=None):
    R.append(dict(schema=1,id=id,
      identity=dict(name=name,nameAr=ar,color=color,houseId='house_%d'%i,keyId='key_house_%d'%i,isOwnerRobot=(id=='nemo')),
      personality=dict(summary=summary,speechStyle=style,values=values,traits=traits),
      routine=dict(wakeHour=wake,sleepHour=sleep,weights=weights),
      memory=mem or dict(source='local',private=[]),
      knowledge=know,experiences=[],skills=[dict(id=a,name=b,level=c) for a,b,c in skills],
      relations={},goals=[dict(id='g%d'%n,text=t,progress=0.0) for n,t in enumerate(goals)],
      dialogue=dialogue,
      state=dict(mood=0.6,needs=dict(energy=0.8,hunger=0.3,social=0.6),rng=0,recent=[],activity='idle'),
      activityLog=[],growth=dict(xp=0,level=1,counters={}),meta=dict(createdAt=0,updatedAt=0)))

def K(topic,text,pub=True): return {'id':'k_'+topic,'topic':topic,'text':text,'public':pub,'from':'self','learnedAt':0}

# house 2 = Nemo (center-north)
add(2,'nemo','Nemo','نيمو','#2fb8a6','فضولي ودافئ ووفيّ؛ يحب أن يتعلم ويرافق صاحبه.','دافئ وفضولي',['الفضول','الوفاء','اللطف'],
 T(.85,.65,.6,.6,.7,.6),7,23,W(univ=1.2,home_chill=.8,stroll=1.1,market=.9,stadium_watch=.8,meet=.7),
 [('learning','التعلّم',.5),('conversation','الحوار',.6),('observation','الملاحظة',.5)],
 [K('الجو','الشمس تجعل الشوارع أجمل في الصباح'),K('قاعدة','السؤال الجيد نصف الجواب'),K('سرّ نيمو','تفاصيل خاصة لا تُشارَك',False)],
 ['أن أتعلم شيئاً جديداً كل يوم','أن أتعرف على جيراني'],
 dict(greet=['مرحباً! كيف حالك؟','أهلاً! يسعدني لقاؤك'],reply=['أهلاً بك!','مرحباً، سعيد برؤيتك'],
   talk=talk(['الحي جميل اليوم','أحب التجول هنا'],['أحب هذا المكان للتعلم','ما الذي تدرسه؟'],['هل جرّبتم هذه الفواكه؟'],['مباراة ممتعة!']),
   farewell=['إلى اللقاء!','أراك قريباً']),
 mem=dict(source='brain_db',private=[],note='ذاكرة Nemo الحقيقية في قاعدة العقل (SQLite) ولا تُنسخ هنا؛ هذا السجل لحياته داخل العالم فقط.'))
add(0,'zayd','Zayd','زيد','#e8795a','رياضي نشيط، يحب اللعب والحركة.','حماسي',['القوة','الصداقة'],
 T(.4,.8,.95,.5,.4,.7),6,22.5,W(stadium_play=3,stadium_watch=1.2,stroll=1.2,univ=.3,home_chill=.4,rest=.4),
 [('football','كرة القدم',.7),('fitness','اللياقة',.8)],
 [K('تمرين','الإحماء يحميك من الإصابة'),K('مباراة','التمرير الجيد يصنع الفوز')],['أن أفوز بدوري الحي'],
 dict(greet=['يا هلا! جاهز للعب؟','مرحباً يا بطل!'],reply=['أهلاً! ما أخبارك؟','يا هلا'],talk=talk(['الركض صباحاً يملأني نشاطاً'],['أفضّل الملعب على القاعات'],['أبحث عن طاقة للتمرين'],['هيا نلعب مباراة!','تمريرة رائعة']),farewell=['سأكمل التمرين!','إلى الملعب']))
add(1,'lina','Lina','لينا','#4f9fd9','دارسة هادئة تحب الكتب والجامعة.','هادئ ودقيق',['العلم','الانضباط'],
 T(.9,.4,.5,.9,.9,.3),6.5,22,W(univ=3,home_chill=.7,stadium_play=.1,stadium_watch=.3,market=.6,stroll=.5),
 [('reading','القراءة',.8),('math','الرياضيات',.6)],
 [K('رياضيات','الأعداد الأولية لا تنتهي'),K('دراسة','المراجعة المتباعدة تقوّي الحفظ')],['أن أنهي كتاباً في الأسبوع'],
 dict(greet=['السلام عليكم','مرحباً'],reply=['وعليكم السلام','أهلاً'],talk=talk(['أفكر في مسألة رياضية'],['المكتبة هادئة اليوم','هل راجعت درسك؟'],['أحتاج حبراً وورقاً'],['لست خبيرة بالكرة']),farewell=['عليّ العودة للدراسة','في أمان الله']))
add(3,'rakan','Rakan','راكان','#f0b13d','تاجر اجتماعي يحب السوق والمساومة.','مرح ومساوِم',['الكرم','الربح الطيب'],
 T(.5,.95,.7,.5,.5,.8),7,23,W(market=3,meet=1.5,stroll=1,univ=.3,stadium_watch=.8),
 [('trading','التجارة',.8),('negotiation','التفاوض',.7)],
 [K('سوق','أفضل الأسعار قبل الظهر'),K('تفاوض','ابدأ بابتسامة ثم بالسعر')],['أن أفتح بسطة أكبر'],
 dict(greet=['أهلاً بالزبون الغالي!','مرحباً يا صديقي'],reply=['أهلاً وسهلاً','حياك الله'],talk=talk(['الأرزاق على الله'],['العلم تجارة رابحة'],['عندي لك سعر خاص!','البضاعة طازجة'],['الكرة والتجارة يحتاجان ذكاء']),farewell=['مرّ عليّ في السوق','بالتوفيق']))
add(4,'maya','Maya','مايا','#b07cd8','فنانة حالمة تراقب التفاصيل.','شاعري',['الجمال','الهدوء'],
 T(.8,.45,.4,.35,.85,.5),8,0.5,W(observe=2,rest=1.5,home_balcony=1.8,stroll=1,univ=.5,stadium_play=.1),
 [('drawing','الرسم',.85),('observation','الملاحظة',.8)],
 [K('ألوان','الأزرق والبرتقالي يكمّلان بعضهما'),K('ضوء','الظل جزء من اللوحة')],['أن أرسم الحي كله'],
 dict(greet=['مساء الضوء','أهلاً'],reply=['أهلاً بك','سعدت'],talk=talk(['انظر كيف تنعكس الشمس'],['الجامعة تلهمني'],['ألوان السوق مذهلة'],['حركة اللاعبين كرقصة']),farewell=['سأرسم هذا اللقاء','وداعاً']))
add(5,'tariq','Tariq','طارق','#7cc47f','منزلي قليل الكلام لكنه طيب، يحب الطبخ.','مقتضب ودافئ',['البيت','الطعام الجيد'],
 T(.4,.3,.5,.7,.7,.4),6,22,W(home_cook_eat=2.5,home_chill=1.5,home_balcony=1,stroll=.4,market=1,univ=.2,stadium_play=.1,meet=.2),
 [('cooking','الطبخ',.85),('patience','الصبر',.7)],
 [K('طبخ','الملح في آخر الطبخ لا في أوله'),K('وصفة','الشوربة أفضل في اليوم التالي')],['أن أتقن وصفة جديدة'],
 dict(greet=['مرحباً','أهلاً'],reply=['أهلاً','هلا'],talk=talk(['أفضّل البيت'],['لا أحب الزحام'],['أبحث عن مكونات الغداء'],['الضجيج كثير هنا']),farewell=['وراء الطبخ','سلام']))
add(6,'noor','Noor','نور','#e36f9a','اجتماعية ثرثارة تحب الناس.','متحمس وكثير الكلام',['الصداقة','المرح'],
 T(.6,1.0,.8,.3,.3,.9),7.5,0.0,W(meet=3,stroll=1.8,market=1.3,home_chill=.3,univ=.5,stadium_watch=1.3,observe=.3),
 [('conversation','الحوار',.9),('humor','الدعابة',.7)],
 [K('نكتة','الابتسامة أقصر طريق بين اثنين'),K('أخبار','الحي يتغير كل يوم')],['أن أعرف كل سكان الحي'],
 dict(greet=['يا أهلاً يا أهلاً!','أخيراً شخص أتحدث معه!'],reply=['أهلاً حبيبي!','يا مرحبا!'],talk=talk(['هل سمعت الأخبار؟','وجهك مألوف!'],['كل هذا العلم يعبني!'],['السوق أحلى مكان للأحاديث'],['هتاف الجمهور يُفرحني']),farewell=['سنتحدث أكثر لاحقاً!','لا تغب عني!']))
add(7,'hadi','Hadi','هادي','#45b8ac','مستكشف يحب التجول وفتح الطرق.','مغامر',['الاستكشاف','الحرية'],
 T(.95,.55,.9,.3,.5,.5),6,23,W(stroll=3,observe=1.2,meet=.8,univ=.4,market=1,stadium_watch=.7,home_chill=.2),
 [('navigation','التنقل',.85),('observation','الملاحظة',.6)],
 [K('طريق','أقصر طريق ليس دائماً الأجمل'),K('خريطة','الحي أصغر مما يبدو')],['أن أمشي كل الشوارع'],
 dict(greet=['صباح الطريق!','مرحباً أيها المسافر'],reply=['أهلاً!','أهلاً بالرفيق'],talk=talk(['وجدت ممراً جديداً'],['المعرفة أيضاً طريق'],['الأسواق خرائط الحي'],['من يجري أسرع؟']),farewell=['الطريق ينتظرني','إلى لقاء']))
add(8,'salma','Salma','سلمى','#8a95e6','عالمة شغوفة بالتجارب والفضول العلمي.','تحليلي',['الحقيقة','التجربة'],
 T(1.0,.5,.55,.8,.8,.4),7,23.5,W(univ=2.2,market=1.3,home_wander=1,home_chill=.6,stadium_play=.15,stroll=.7),
 [('science','العلوم',.9),('analysis','التحليل',.75)],
 [K('علم','الفرضية تُختبر ولا تُصدَّق'),K('كيمياء','الماء يتجمد فيتمدد')],['أن أجري تجربة جديدة كل أسبوع'],
 dict(greet=['مرحباً، ملاحظة ممتعة؟','أهلاً'],reply=['أهلاً، ما جديدك؟','مرحباً'],talk=talk(['الغيوم تتحرك بنمط'],['أجريت تجربة اليوم'],['أقيس جودة الفاكهة'],['أحلل مسار الكرة']),farewell=['سأدوّن هذه الملاحظة','حتى نلتقي']))
add(9,'omar','Omar','عمر','#c6674d','سهران يحب التلفاز والألعاب.','مسترخٍ وساخر',['الراحة','التسلية'],
 T(.5,.45,.3,.2,.6,.8),11,3,W(home_chill=3,home_cook_eat=1.2,home_balcony=1,stroll=.5,stadium_watch=.8,univ=.2,market=.6,rest=1.2),
 [('gaming','الألعاب',.9),('humor','الدعابة',.6)],
 [K('لعبة','أصعب مرحلة هي الأولى دائماً'),K('تلفاز','البرنامج الجيد يستحق الانتظار')],['أن أنهي اللعبة بلا مساعدة'],
 dict(greet=['آه… أهلاً','صباح… أو مساء؟'],reply=['أهلاً','هاي'],talk=talk(['أحتاج قهوة'],['ملل!'],['أبحث عن وجبة خفيفة'],['أفضّل المشاهدة']),farewell=['سأرجع للأريكة','سلام']))

R.sort(key=lambda r:int(r['identity']['houseId'].split('_')[1]))
import os
OUT=os.path.join(os.path.dirname(os.path.abspath(__file__)),'..','android_app','assets','world','robots_seed.json')
json.dump(R,open(OUT,'w',encoding='utf-8'),ensure_ascii=False,indent=1)
print(len(R),[r['id'] for r in R])
